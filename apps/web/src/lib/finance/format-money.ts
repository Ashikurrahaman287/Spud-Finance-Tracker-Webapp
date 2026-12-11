export function formatMinorAmount(amountMinor: number | string, currencyCode: string): string {
  const currency = currencyCode.toUpperCase();
  const fractionDigits = new Intl.NumberFormat("en-US", {
    style: "currency",
    currency,
  }).resolvedOptions().maximumFractionDigits ?? 2;

  if (typeof amountMinor === "number") {
    return new Intl.NumberFormat("en-US", {
      style: "currency",
      currency,
      minimumFractionDigits: fractionDigits,
      maximumFractionDigits: fractionDigits,
    }).format(amountMinor / 10 ** fractionDigits);
  }

  const amount = BigInt(amountMinor);
  const zero = BigInt(0);
  const negative = amount < zero;
  const absolute = negative ? -amount : amount;
  const divisor = BigInt(10) ** BigInt(fractionDigits);
  const whole = absolute / divisor;
  const fraction = (absolute % divisor).toString().padStart(fractionDigits, "0");
  const wholeText = new Intl.NumberFormat("en-US", { maximumFractionDigits: 0 }).format(whole);
  const parts = new Intl.NumberFormat("en-US", {
    style: "currency",
    currency,
    minimumFractionDigits: fractionDigits,
    maximumFractionDigits: fractionDigits,
  }).formatToParts(negative ? -0.01 : 0);
  return parts.map((part) => {
    if (part.type === "integer") return wholeText;
    if (part.type === "fraction") return fraction;
    if (part.type === "group") return "";
    return part.value;
  }).join("");
}
