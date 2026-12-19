import 'models.dart';

enum GroupClass { solo, small, large }

class ContentClassifier {
  static const knownCategoryPrefixes = <String, String>{
    'MISTS': 'The Mists',
    'MIST': 'The Mists',
    'AVALON': 'Avalonian Roads',
    'CORRUPTED': 'Corrupted Dungeons',
    'HELLGATE': 'Hellgates',
  };

  static String classify(KillEvent event) {
    final category = event.category?.toUpperCase();
    final location = event.location?.toUpperCase();
    if (location?.contains('DEPTH') ?? false) return 'The Depths';
    if (location?.contains('ANCIENT_MIST') ?? false) return 'Ancient Mists';
    if (category != null) {
      if (category.contains('CORRUPTED_DUNGEON_STALKER') ||
          category.contains('CORRUPTED_STALKER')) {
        return 'Corrupted Dungeons — Stalker';
      }
      if (category.contains('CORRUPTED_DUNGEON_SLAYER') ||
          category.contains('CORRUPTED_SLAYER')) {
        return 'Corrupted Dungeons — Slayer';
      }
      for (final entry in knownCategoryPrefixes.entries) {
        if (category.startsWith(entry.key)) return entry.value;
      }
    }
    final area = event.killArea.toUpperCase();
    if (area == 'HELLGATE') return 'Hellgates';
    if (area == 'CORRUPTED_DUNGEON') return 'Corrupted Dungeons';
    if (area == 'MISTS') return 'The Mists';
    if (area == 'AVALON_ROAD' || area == 'AVALONIAN_ROAD') {
      return 'Avalonian Roads';
    }
    if (area == 'OPEN_WORLD') {
      return location != null && location.contains('DEPTH')
          ? 'The Depths'
          : 'Open-world PvP';
    }
    if (category?.contains('ZVZ') ?? false) return 'ZvZ';
    return 'Unclassified';
  }

  static GroupClass group(int visibleParticipants) {
    if (visibleParticipants <= 1) return GroupClass.solo;
    if (visibleParticipants <= 7) return GroupClass.small;
    return GroupClass.large;
  }
}

class DuelQualification {
  const DuelQualification({
    required this.genuineOneVsOne,
    required this.ipDifference,
    required this.fairUnder100,
    required this.lowerIpWon,
    required this.outlier,
    required this.confidence,
    required this.reason,
  });

  final bool genuineOneVsOne;
  final double ipDifference;
  final bool fairUnder100;
  final bool lowerIpWon;
  final bool outlier;
  final double confidence;
  final String reason;

  factory DuelQualification.from(KillEvent event) {
    final participantIds = event.participants
        .map((participant) => participant.player.id)
        .toSet();
    final visible =
        event.groupSize == 1 &&
        event.participantCount != null &&
        event.participantCount! <= 2 &&
        participantIds.length == 1 &&
        participantIds.contains(event.killer.id);
    final killerIp = event.killer.averageItemPower;
    final victimIp = event.victim.averageItemPower;
    if (!visible || killerIp == null || victimIp == null) {
      return DuelQualification(
        genuineOneVsOne: false,
        ipDifference: killerIp == null || victimIp == null
            ? 0
            : (killerIp - victimIp).abs(),
        fairUnder100: false,
        lowerIpWon: false,
        outlier: false,
        confidence: 0.15,
        reason:
            'Group, IP, or participant identity is incomplete; a duel is not inferred.',
      );
    }
    final difference = (killerIp - victimIp).abs();
    final lowerWon = killerIp < victimIp;
    return DuelQualification(
      genuineOneVsOne: true,
      ipDifference: difference,
      fairUnder100: difference <= 100,
      lowerIpWon: lowerWon,
      outlier: difference > 100 && !lowerWon,
      confidence: event.participants.length == 1 ? 0.85 : 0.65,
      reason: event.participants.length == 1
          ? 'One visible attacker and victim; healing/damage contributions unavailable outside this record.'
          : 'One-versus-one inferred from group counts; no separate fight identity is exposed.',
    );
  }
}
