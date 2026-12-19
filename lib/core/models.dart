class EventItem {
  const EventItem({
    required this.type,
    required this.count,
    required this.quality,
    required this.enchantment,
    required this.slot,
    required this.container,
    this.activeSpells = const [],
    this.passiveSpells = const [],
  });

  final String type;
  final int count;
  final int quality;
  final int enchantment;
  final String slot;
  final String container;
  final List<String> activeSpells;
  final List<String> passiveSpells;
}

class PlayerSnapshot {
  const PlayerSnapshot({
    required this.id,
    required this.name,
    required this.guildId,
    required this.guildName,
    required this.allianceId,
    required this.allianceName,
    required this.averageItemPower,
    required this.killFame,
    required this.deathFame,
    required this.items,
  });

  final String id;
  final String name;
  final String guildId;
  final String guildName;
  final String allianceId;
  final String allianceName;
  final double? averageItemPower;
  final int? killFame;
  final int? deathFame;
  final List<EventItem> items;
}

class EventParticipant {
  const EventParticipant({
    required this.player,
    required this.damage,
    required this.healing,
  });

  final PlayerSnapshot player;
  final double? damage;
  final double? healing;
}

class KillEvent {
  const KillEvent({
    required this.eventId,
    required this.serverId,
    required this.timestamp,
    required this.battleId,
    required this.killFame,
    required this.creditedKillFame,
    required this.deathFame,
    required this.location,
    required this.killArea,
    required this.category,
    required this.groupSize,
    required this.participantCount,
    required this.killer,
    required this.victim,
    required this.participants,
    this.groupMembers = const [],
  });

  final int eventId;
  final String serverId;
  final DateTime timestamp;
  final int? battleId;
  final int killFame;
  final int creditedKillFame;
  final int deathFame;
  final String? location;
  final String killArea;
  final String? category;
  final int? groupSize;
  final int? participantCount;
  final PlayerSnapshot killer;
  final PlayerSnapshot victim;
  final List<EventParticipant> participants;
  final List<PlayerSnapshot> groupMembers;
}

class CollectorStatus {
  const CollectorStatus({
    required this.serverId,
    this.lastSuccess,
    this.lastError,
    this.imported = 0,
    this.running = false,
    this.rateLimitedUntil,
    this.lastBatchImported = 0,
    this.batchRevision = 0,
    this.currentPage = 0,
    this.lastBatchDurationMs = 0,
    this.eventsPerSecond = 0,
  });

  final String serverId;
  final DateTime? lastSuccess;
  final String? lastError;
  final int imported;
  final bool running;
  final DateTime? rateLimitedUntil;
  final int lastBatchImported;
  final int batchRevision;
  final int currentPage;
  final int lastBatchDurationMs;
  final double eventsPerSecond;

  CollectorStatus copyWith({
    DateTime? lastSuccess,
    String? lastError,
    bool clearError = false,
    int? imported,
    bool? running,
    DateTime? rateLimitedUntil,
    bool clearRateLimit = false,
    int? lastBatchImported,
    int? batchRevision,
    int? currentPage,
    int? lastBatchDurationMs,
    double? eventsPerSecond,
  }) {
    return CollectorStatus(
      serverId: serverId,
      lastSuccess: lastSuccess ?? this.lastSuccess,
      lastError: clearError ? null : (lastError ?? this.lastError),
      imported: imported ?? this.imported,
      running: running ?? this.running,
      rateLimitedUntil: clearRateLimit
          ? null
          : (rateLimitedUntil ?? this.rateLimitedUntil),
      lastBatchImported: lastBatchImported ?? this.lastBatchImported,
      batchRevision: batchRevision ?? this.batchRevision,
      currentPage: currentPage ?? this.currentPage,
      lastBatchDurationMs: lastBatchDurationMs ?? this.lastBatchDurationMs,
      eventsPerSecond: eventsPerSecond ?? this.eventsPerSecond,
    );
  }
}

class LeaderboardRow {
  const LeaderboardRow({
    required this.playerId,
    required this.name,
    required this.kills,
    required this.deaths,
    required this.fame,
    required this.estimatedValue,
  });

  final String playerId;
  final String name;
  final int kills;
  final int deaths;
  final int fame;
  final double? estimatedValue;

  double? get kd => deaths == 0 ? null : kills / deaths;
  double get fameEfficiency => fame / (deaths == 0 ? 1 : deaths);
}

class DatabaseDiagnostics {
  const DatabaseDiagnostics({
    required this.databasePath,
    required this.loadoutDatabasePath,
    required this.databaseBytes,
    required this.eventCount,
    required this.playerCount,
    required this.itemCount,
    required this.battleCount,
    required this.mainDatabaseBytes,
    required this.walBytes,
    required this.shmBytes,
    required this.loadoutDatabaseBytes,
    required this.imageCacheBytes,
    required this.imageCacheFiles,
    required this.allocatedPageBytes,
    required this.pageSize,
    required this.pageCount,
    required this.freelistPages,
    required this.tableStorage,
    required this.storageBreakdownAccurate,
  });

  final String databasePath;
  final String loadoutDatabasePath;
  final int databaseBytes;
  final int eventCount;
  final int playerCount;
  final int itemCount;
  final int battleCount;
  final int mainDatabaseBytes;
  final int walBytes;
  final int shmBytes;
  final int loadoutDatabaseBytes;
  final int imageCacheBytes;
  final int imageCacheFiles;
  final int allocatedPageBytes;
  final int pageSize;
  final int pageCount;
  final int freelistPages;
  final List<TableStorageStats> tableStorage;
  final bool storageBreakdownAccurate;

  int get bytesPerEvent {
    if (eventCount == 0) return 0;
    final eventRelated = tableStorage.where(
      (table) => const {
        'events',
        'event_loadouts',
        'loadout_templates',
        'event_items',
        'event_participants',
        'event_players',
      }.contains(table.name),
    );
    final allocated =
        eventRelated.fold(0, (sum, table) => sum + table.bytes) +
        loadoutDatabaseBytes;
    return (allocated == 0 ? databaseBytes : allocated) ~/ eventCount;
  }

  int get databaseBytesPerEvent =>
      eventCount == 0 ? 0 : databaseBytes ~/ eventCount;
}

class TableStorageStats {
  const TableStorageStats({
    required this.name,
    required this.kind,
    required this.bytes,
    required this.rows,
  });

  final String name;
  final String kind;
  final int bytes;
  final int? rows;

  int? get bytesPerRow => rows == null || rows == 0 ? null : bytes ~/ rows!;
}

class DashboardSummary {
  const DashboardSummary({
    required this.eventCount,
    required this.totalVictimFame,
    required this.opposingIdentities,
  });

  final int eventCount;
  final int totalVictimFame;
  final int opposingIdentities;
}

class WeaponRanking {
  const WeaponRanking({required this.type, required this.kills});

  final String type;
  final int kills;
}

class RegionalSnapshot {
  const RegionalSnapshot({
    required this.eventCount,
    required this.activePlayers,
    required this.topPlayer,
    required this.topWeapon,
    required this.juiciestFame,
    required this.juiciestPair,
    required this.lastEventAt,
    required this.contentLeaders,
  });

  final int eventCount;
  final int activePlayers;
  final String? topPlayer;
  final String? topWeapon;
  final int juiciestFame;
  final String? juiciestPair;
  final DateTime? lastEventAt;
  final List<ContentLeader> contentLeaders;
}

class ContentLeader {
  const ContentLeader({
    required this.content,
    required this.player,
    required this.kills,
    required this.fame,
  });

  final String content;
  final String player;
  final int kills;
  final int fame;
}
