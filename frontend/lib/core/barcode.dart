class WeightedBarcode {
  const WeightedBarcode({required this.plu, required this.quantity});

  final String plu;
  final double quantity;
}

WeightedBarcode? parseWeightedEan(String code) {
  if (!RegExp(r'^2[0-9]\d{11}$').hasMatch(code)) return null;
  final checkDigit = int.parse(code[12]);
  var sum = 0;
  for (var index = 0; index < 12; index++) {
    final positionFromRight = 12 - index;
    final multiplier = positionFromRight.isEven ? 3 : 1;
    sum += int.parse(code[index]) * multiplier;
  }
  if ((10 - (sum % 10)) % 10 != checkDigit) return null;
  return WeightedBarcode(
    plu: code.substring(2, 7),
    quantity: int.parse(code.substring(7, 12)) / 1000,
  );
}
