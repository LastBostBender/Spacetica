import { Blend } from "lucide-react";
import { formatCredits } from "../lib/credits";

type CreditAmountProps = {
  value: number;
  iconSize?: number;
  className?: string;
};

export function CreditAmount({
  value,
  iconSize = 10,
  className,
}: CreditAmountProps) {
  const formatted = formatCredits(value);
  return (
    <span
      className={["finance-credit-amount", className].filter(Boolean).join(" ")}
      role="img"
      aria-label={formatted + " créditos"}
    >
      {formatted}
      <Blend size={iconSize} strokeWidth={1.8} aria-hidden="true" />
    </span>
  );
}
