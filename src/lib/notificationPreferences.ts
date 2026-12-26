export type ProbeStopReason = "capacity_full" | "life_exhausted" | "planned_cycles_complete";
export type ProbeNotificationReason = ProbeStopReason | "other";
export type ProbeNotificationPreferences = { enabled: boolean; reasons: Record<ProbeNotificationReason, boolean> };
export type NotificationPreferences = { probes: ProbeNotificationPreferences };
export const DEFAULT_NOTIFICATION_PREFERENCES: NotificationPreferences = { probes: { enabled: true, reasons: { capacity_full: true, life_exhausted: true, planned_cycles_complete: true, other: true } } };
function isEnabled(value: unknown, fallback: boolean): boolean { return typeof value === "boolean" ? value : fallback; }
export function readNotificationPreferences(userId: string): NotificationPreferences {
  try {
    const raw = window.localStorage.getItem(`spacetica:notifications:v1:${userId}`);
    if (!raw) return DEFAULT_NOTIFICATION_PREFERENCES;
    const parsed = JSON.parse(raw) as Partial<NotificationPreferences>;
    const probes = parsed.probes;
    const reasons = probes?.reasons;
    return { probes: { enabled: isEnabled(probes?.enabled, true), reasons: { capacity_full: isEnabled(reasons?.capacity_full, true), life_exhausted: isEnabled(reasons?.life_exhausted, true), planned_cycles_complete: isEnabled(reasons?.planned_cycles_complete, true), other: isEnabled(reasons?.other, true) } } };
  } catch { return DEFAULT_NOTIFICATION_PREFERENCES; }
}
export function writeNotificationPreferences(userId: string, preferences: NotificationPreferences): void {
  try { window.localStorage.setItem(`spacetica:notifications:v1:${userId}`, JSON.stringify(preferences)); }
  catch { /* Keep active preferences in memory if browser storage is unavailable. */ }
}
export function resolveProbeNotificationReason(stopReason: ProbeStopReason | null): ProbeNotificationReason { return stopReason ?? "other"; }
export function isProbeNotificationEnabled(preferences: ProbeNotificationPreferences, stopReason: ProbeStopReason | null): boolean { return preferences.enabled && preferences.reasons[resolveProbeNotificationReason(stopReason)]; }
