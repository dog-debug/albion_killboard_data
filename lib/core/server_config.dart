class AlbionServer {
  const AlbionServer({
    required this.id,
    required this.name,
    required this.region,
    required this.gameInfoBase,
    required this.marketBase,
  });

  final String id;
  final String name;
  final String region;
  final String gameInfoBase;
  final String marketBase;

  static const americas = AlbionServer(
    id: 'americas',
    name: 'Americas',
    region: 'US / LATAM',
    gameInfoBase: 'https://gameinfo.albiononline.com/api/gameinfo',
    marketBase: 'https://west.albion-online-data.com/api/v2',
  );
  static const europe = AlbionServer(
    id: 'europe',
    name: 'Europe',
    region: 'EMEA',
    gameInfoBase: 'https://gameinfo-ams.albiononline.com/api/gameinfo',
    marketBase: 'https://europe.albion-online-data.com/api/v2',
  );
  static const asia = AlbionServer(
    id: 'asia',
    name: 'Asia',
    region: 'APAC',
    gameInfoBase: 'https://gameinfo-sgp.albiononline.com/api/gameinfo',
    marketBase: 'https://east.albion-online-data.com/api/v2',
  );
  static const all = [americas, europe, asia];

  static AlbionServer byId(String id) =>
      all.firstWhere((server) => server.id == id);
}
