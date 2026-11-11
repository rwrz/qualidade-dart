String ednString(String value) => '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';

/// crapper's number: four places, trailing zeros dropped, always a decimal.
String ednNumber(num? value) {
  if (value == null) return 'nil';
  var text = value.toStringAsFixed(4);
  text = text.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  if (!text.contains('.')) text = '$text.0';
  return text;
}
