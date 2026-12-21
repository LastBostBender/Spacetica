export type SupplyResource = "fuel" | "food" | "water";
export type ProbeStopReason = "capacity_full" | "life_exhausted" | "planned_cycles_complete";
export type ProbeNotificationReason = ProbeStopReason | "other";

export type ProbeNotificationPreferences = {
  enabled: boolean;
  reasons: Record<ProbeNotificationReason, boolean>;
};

export type SupplyNotificationPreference = {
  enabled: boolean;
  threshold: number;
};

export type SupplyNotificationPreferences = {
  enabled: boolean;
  resources: Record<SupplyResource, SupplyNotificationPreference>;
};

export type NotificationPreferences = {
  probes: ProbeNotificationPreferences;
  supplies: SupplyNotificationPreferences;
};

export const DEFAULT_NOTIFICATION_PREFERENCES: NotificationPreferences = {
  probes: {
    enabled: true,
    reasons: {
      capacity_full: true,
      life_exhausted: true,
      planned_cycles_complete: true,
      other: true,
    },
  },
  supplies: {
    enabled: true,
    resources: {
      fuel: { enabled: true, threshold: 10 },
      food: { enabled: true, threshold: 10 },
      water: { enabled: true, threshold: 10 },
    },
  },
};

function normalizeThreshold(value: unknown): number {
  const numeric = typeof value === "number" ? value : Number(value);
  if (!Number.isFinite(numeric)) return 10;
  return Math.min(45, Math.max(10, Math.round(numeric)));
}

function isEnabled(value: unknown, fallback: boolean): boolean {
  return typeof value === "boolean" ? value : fallback;
}

export function readNotificationPreferences(userId: string): NotificationPreferences {
  try {
    const raw = window.localStorage.getItem(`spacetica:notifications:v1:${userId}`);
    if (!raw) return DEFAULT_NOTIFICATION_PREFERENCES;
    const parsed = JSON.parse(raw) as Partial<NotificationPreferences>;
    const probes = parsed.probes;
    const reasons = probes?.reasons;
    const supplies = parsed.supplies;
    const resources = supplies?.resources;

    return {
      probes: {
        enabled: isEnabled(probes?.enabled, true),
        reasons: {
          capacity_full: isEnabled(reasons?.capacity_full, true),
          life_exhausted: isEnabled(reasons?.life_exhausted, true),
          planned_cycles_complete: isEnabled(reasons?.planned_cycles_complete, true),
          other: isEnabled(reasons?.other, true),
        },
      },
      supplies: {
        enabled: isEnabled(supplies?.enabled, true),
        resources: {
          fuel: {
            enabled: isEnabled(resources?.fuel?.enabled, true),
            threshold: normalizeThreshold(resources?.fuel?.threshold),
          },
          food: {
            enabled: isEnabled(resources?.food?.enabled, true),
            threshold: normalizeThreshold(resources?.food?.threshold),
          },
          water: {
            enabled: isEnabled(resources?.water?.enabled, true),
            threshold: normalizeThreshold(resources?.water?.threshold),
          },
        },
      },
    };
  } catch {
    return DEFAULT_NOTIFICATION_PREFERENCES;
  }
}

export function writeNotificationPreferences(userId: string, preferences: NotificationPreferences): void {
  try {
    window.localStorage.setItem(
      `spacetica:notifications:v1:${userId}`,
      JSON.stringify(preferences),
    );
  } catch {
    // Keep the active preferences in memory if browser storage is unavailable.
  }
}

export function resolveProbeNotificationReason(
  stopReason: ProbeStopReason | null,
): ProbeNotificationReason {
  return stopReason ?? "other";
}

export function isProbeNotificationEnabled(
  preferences: ProbeNotificationPreferences,
  stopReason: ProbeStopReason | null,
): boolean {
  return preferences.enabled && preferences.reasons[resolveProbeNotificationReason(stopReason)];
}

export function isSupplyNotificationEnabled(
  preferences: SupplyNotificationPreferences,
  resource: SupplyResource,
): boolean {
  return preferences.enabled && preferences.resources[resource].enabled;
}
