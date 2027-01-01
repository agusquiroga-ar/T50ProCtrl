// Región del servidor de Ecovacs por país. Datos de deebot-client (GPL-3.0).

const _regions = <String, String>{
  'eu': 'AD AL AT AX BA BE BG BY CH CY CZ DE DK EE ES FI FO FR GB GG GI GR HR HU IE IM IS IT JE LI LT LU LV MC MD ME MK MT NL NO PL PT RO RS RU SE SI SJ SK SM UA VA',
  'as': 'AE AF AM AZ BD BH BN BT CC CX GE HK ID IL IN IO IQ IR JO JP KG KH KP KR KW KZ LA LB LK MM MN MO MV MY NP OM PH PK PS QA SA SG SY TH TJ TM TR TW UZ VN YE',
  'na': 'AG AI AW BB BL BM BQ BS BZ CA CR CU CW DM DO GD GL GP GT HN HT JM KN KY LC MF MQ MS MX NI PA PM PR SV SX TC TT US VC VG VI',
};

/// Sufijo regional de los hosts: vacío para China y `-ww` si no hay otro.
String regionPostfix(String country) {
  final code = country.toUpperCase();
  if (code == 'CN') return '';
  for (final MapEntry(key: region, value: countries) in _regions.entries) {
    if (countries.split(' ').contains(code)) return '-$region';
  }
  return '-ww';
}
