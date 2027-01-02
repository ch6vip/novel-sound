# Compressed read-aloud test inputs

These original test inputs contain a six-second 440 Hz sine wave.
They were generated locally with the installed FFmpeg on 2027-01-02.
They contain no third-party music or recordings. Device tests mute playback.

The input for each command is `-f lavfi -i sine=frequency=440:sample_rate=48000 -t 6 -ac 1`.

- MP3 uses `-c:a libmp3lame -b:a 64k -write_xing 0 -id3v2_version 0`.
- AAC uses `-c:a aac -b:a 64k -f adts`.
- Opus uses `-c:a libopus -b:a 32k -f ogg`.
- FLAC uses `-f lavfi -i sine=frequency=440:sample_rate=16000 -t 6 -ac 1 -c:a flac -compression_level 5`.

The tests append a prefix while keeping the producer open. They require actual
Media3 position advancement before appending the tail and signalling completion.
