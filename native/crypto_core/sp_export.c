/* 明文导出：把已经下载完整的 CENC 文件顺序读成可播放视图并写到目标 fd。
 *
 * 这里不复刻解密逻辑，而是复用 sp_stream：它已经负责把 moov 中的 enca
 * 恢复为原格式、把 senc/tenc/saiz/saio/sinf/pssh 改成等长 free，并对样本
 * 做 AES-CTR/子样本解密。因此顺序读到的就是普通播放器可识别的 MP4/M4A。
 *
 * 输出使用 fd 而不是路径，是为了让 Android 可以把 SAF Document 的
 * ParcelFileDescriptor 直接交给本层；目标仍是先写 .part，成功后由调用方
 * rename，避免半成品以正式文件名出现。
 */
#define _FILE_OFFSET_BITS 64

#include "sp_crypto.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#if defined(_WIN32)
#include <io.h>
#define SP_OPEN_READ (_O_RDONLY | _O_BINARY)
#define sp_open _open
#define sp_close _close
#define sp_fstat _fstat64
#define sp_stat_t struct _stat64
#define sp_lseek _lseeki64
#define sp_read _read
#define sp_write _write
#define sp_sync _commit
#else
#include <unistd.h>
#define SP_OPEN_READ O_RDONLY
#define sp_open open
#define sp_close close
#define sp_fstat fstat
#define sp_stat_t struct stat
#define sp_lseek lseek
#define sp_read read
#define sp_write write
#define sp_sync fsync
#endif

#define SP_EXPORT_BUFFER_BYTES (64u * 1024u)

typedef struct {
    int fd;
} sp_local_file;

static int64_t sp_local_size(void *opaque) {
    sp_local_file *file = (sp_local_file *)opaque;
    sp_stat_t info;
    if (file == NULL || sp_fstat(file->fd, &info) != 0) return -1;
    return (int64_t)info.st_size;
}

static ptrdiff_t sp_local_read_at(
        void *opaque, uint64_t offset, uint8_t *buffer, size_t length) {
    sp_local_file *file = (sp_local_file *)opaque;
    size_t done = 0;
    while (done < length) {
#if defined(_WIN32)
        /* Windows 没有 pread，用 seek + read 模拟；导出是单线程顺序读。 */
        const __int64 previous = sp_lseek(file->fd, 0, SEEK_CUR);
        if (previous < 0) return -1;
        if (sp_lseek(file->fd, (__int64)(offset + (uint64_t)done), SEEK_SET) < 0) {
            return -1;
        }
        const int count = sp_read(
            file->fd, buffer + done, (unsigned int)(length - done));
        const int saved_errno = errno;
        sp_lseek(file->fd, previous, SEEK_SET);
        errno = saved_errno;
#else
        const ssize_t count = pread(file->fd, buffer + done, length - done,
                                    (off_t)(offset + (uint64_t)done));
#endif
        if (count < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (count == 0) break;
        done += (size_t)count;
    }
    return (ptrdiff_t)done;
}

static void sp_local_cancel(void *opaque) {
    /* 本地文件没有网络连接；取消由调用方在导出循环外处理。 */
    (void)opaque;
}

static void sp_local_close(void *opaque) {
    sp_local_file *file = (sp_local_file *)opaque;
    if (file == NULL) return;
    sp_close(file->fd);
    free(file);
}

static sp_status sp_export_error_code(const sp_error *error, sp_status fallback) {
    return error != NULL && error->code != SP_OK ? error->code : fallback;
}

static sp_status sp_write_all(
        int fd, const uint8_t *data, size_t length, sp_error *error) {
    size_t done = 0;
    while (done < length) {
#if defined(_WIN32)
        const int count = sp_write(fd, data + done, (unsigned int)(length - done));
#else
        const ssize_t count = write(fd, data + done, length - done);
#endif
        if (count < 0) {
            if (errno == EINTR) continue;
            return sp_error_set(error, SP_ERR_IO, "exported audio write failed");
        }
        if (count == 0) {
            return sp_error_set(error, SP_ERR_IO, "exported audio write stalled");
        }
        done += (size_t)count;
    }
    return SP_OK;
}

sp_status sp_export_to_fd(
        const char *input_path, int output_fd, const uint8_t key[16],
        uint64_t *progress, sp_error *error) {
    if (input_path == NULL || output_fd < 0 || key == NULL) {
        if (output_fd >= 0) sp_close(output_fd);
        return sp_error_set(error, SP_ERR_FORMAT, "invalid audio export arguments");
    }
    if (progress != NULL) *progress = 0;

#if defined(_WIN32)
    /* 调用方可能用普通 open() 打开目标 fd；Windows 文本模式会把 \n 写成 \r\n。 */
    if (_setmode(output_fd, _O_BINARY) < 0) {
        sp_close(output_fd);
        return sp_error_set(error, SP_ERR_IO, "cannot switch exported audio to binary mode");
    }
#endif

    sp_local_file *file = (sp_local_file *)calloc(1, sizeof(*file));
    if (file == NULL) {
        sp_close(output_fd);
        return sp_error_set(error, SP_ERR_MEMORY, "out of memory opening audio export");
    }
    file->fd = sp_open(input_path, SP_OPEN_READ);
    if (file->fd < 0) {
        free(file);
        sp_close(output_fd);
        return sp_error_set(error, SP_ERR_IO, "cannot open encrypted audio");
    }

    sp_io io;
    io.user = file;
    io.size = sp_local_size;
    io.read_at = sp_local_read_at;
    io.cancel = sp_local_cancel;
    io.close = sp_local_close;

    /* open 失败时 I/O 上下文仍归调用方，需要自己关闭输入 fd。 */
    sp_stream *stream = sp_stream_open(&io, key, error);
    if (stream == NULL) {
        sp_local_close(file);
        sp_close(output_fd);
        return sp_export_error_code(error, SP_ERR_FORMAT);
    }
    const int64_t total = sp_stream_size(stream);
    if (total < 0) {
        sp_stream_close(stream);
        sp_close(output_fd);
        return sp_error_set(error, SP_ERR_FORMAT, "encrypted audio has no size");
    }

    sp_status status = SP_OK;
    uint8_t *buffer = (uint8_t *)malloc(SP_EXPORT_BUFFER_BYTES);
    if (buffer == NULL) {
        status = sp_error_set(error, SP_ERR_MEMORY, "out of memory exporting audio");
    }

    int64_t offset = 0;
    while (status == SP_OK && offset < total) {
        const ptrdiff_t count = sp_stream_read(stream, buffer, SP_EXPORT_BUFFER_BYTES, error);
        if (count < 0) {
            status = sp_export_error_code(error, SP_ERR_IO);
            break;
        }
        if (count == 0) {
            status = sp_error_set(error, SP_ERR_FORMAT, "encrypted audio ended early");
            break;
        }
        status = sp_write_all(output_fd, buffer, (size_t)count, error);
        if (status != SP_OK) break;
        offset += count;
        if (progress != NULL) *progress = (uint64_t)offset;
    }

    free(buffer);
    sp_stream_close(stream);

    if (status == SP_OK && offset != total) {
        status = sp_error_set(error, SP_ERR_FORMAT, "audio export size mismatch");
    }
    if (status == SP_OK && sp_sync(output_fd) != 0) {
        status = sp_error_set(error, SP_ERR_IO, "cannot sync exported audio");
    }
    if (sp_close(output_fd) != 0 && status == SP_OK) {
        status = sp_error_set(error, SP_ERR_IO, "cannot close exported audio");
    }
    return status;
}
