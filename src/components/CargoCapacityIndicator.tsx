import { Box, Boxes } from "lucide-react";

type CargoCapacityIndicatorProps = {
  usedM3: number;
  capacityM3: number;
};

export function CargoCapacityIndicator({
  usedM3,
  capacityM3,
}: CargoCapacityIndicatorProps) {
  const capacity = Math.max(0, capacityM3);
  const used = Math.max(0, usedM3);
  const occupancyPercent = capacity > 0
    ? Math.min(100, (used / capacity) * 100)
    : 0;
  const occupiedSegments = Math.min(
    10,
    Math.floor((occupancyPercent + 0.000001) / 10),
  );

  return (
    <div
      className="cargo-capacity-meter"
      role="progressbar"
      aria-label="Ocupación de la bodega"
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(occupancyPercent)}
      aria-valuetext={Math.round(occupancyPercent) + "% de la bodega ocupada"}
      title={Math.round(occupancyPercent) + "% de la bodega ocupada"}
    >
      <Box
        className={"cargo-capacity-meter__box" + (occupiedSegments > 0 ? " is-active" : "")}
        strokeWidth={1.9}
        aria-hidden="true"
      />
      <span className="cargo-capacity-meter__dots" aria-hidden="true">
        {Array.from({ length: 8 }, (_, index) => (
          <span
            className={"cargo-capacity-meter__dot" + (index < occupiedSegments - 1 ? " is-filled" : "")}
            key={index}
          />
        ))}
      </span>
      <Boxes
        className={"cargo-capacity-meter__boxes" + (occupiedSegments === 10 ? " is-full" : "")}
        strokeWidth={1.9}
        aria-hidden="true"
      />
    </div>
  );
}
