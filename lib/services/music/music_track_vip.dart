import 'music_models.dart';

/// Catalogue presentation only. Download prices, playback failures and trials
/// are not VIP badges.
class MusicTrackVipParser {
  const MusicTrackVipParser._();

  static bool? qq(Map<String, dynamic> song) {
    final pay = MusicJson.mapOrNull(song['pay']);
    if (pay == null) return null;
    final monthly = pay['pay_month'];
    final playback = pay['pay_play'];
    if (monthly is! num || playback is! num) return null;
    if (!(monthly == 0 || monthly == 1)) return null;
    if (!(playback == 0 || playback == 1)) return null;
    return monthly == 1 && playback == 1;
  }

  static bool? netease(
    Map<String, dynamic> song,
    Map<String, dynamic>? privilege,
  ) {
    if (song.containsKey('fee') && song['fee'] != null) {
      return _fee(song);
    }
    final id = MusicJson.positiveIdText(song['id']);
    if (id.isEmpty) return null;
    final nested = MusicJson.mapOrNull(song['privilege']);
    if (nested != null && MusicJson.positiveIdText(nested['id']) == id) {
      if (nested['fee'] != null) return _fee(nested);
    }
    if (privilege != null && MusicJson.positiveIdText(privilege['id']) == id) {
      return _fee(privilege);
    }
    return null;
  }

  static Map<String, Map<String, dynamic>> neteasePrivileges(Object? values) {
    final result = <String, Map<String, dynamic>>{};
    for (final item in MusicJson.list(values)) {
      final privilege = MusicJson.mapOrNull(item);
      if (privilege == null) continue;
      final id = MusicJson.positiveIdText(privilege['id']);
      if (id.isEmpty) continue;
      result[id] = privilege;
    }
    return result;
  }

  static bool? _fee(Map<String, dynamic> value) {
    final fee = MusicJson.integer(value['fee']);
    switch (fee) {
      case 1:
        return true;
      case 0:
      case 4:
      case 8:
        return false;
      default:
        return null;
    }
  }
}
