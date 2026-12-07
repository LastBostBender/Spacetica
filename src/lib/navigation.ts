import { supabase } from "./supabase";

export function windowContextSuffix(): string {
  if (typeof window === "undefined") return "";
  return new URLSearchParams(window.location.search).get("spaceticaWindow") === "1"
    ? "?spaceticaWindow=1"
    : "";
}

export function withWindowContext(path: string): string {
  return `${path}${windowContextSuffix()}`;
}

export function getAuthCallbackUrl(): string {
  return new URL(`${import.meta.env.BASE_URL}auth/callback${windowContextSuffix()}`, window.location.origin).toString();
}

export async function getUserEntryRoute(userId: string): Promise<"/dashboard" | "/create-ship"> {
  const { data, error } = await supabase
    .from("ships")
    .select("id")
    .eq("player_id", userId)
    .maybeSingle();

  if (error) throw error;
  return data ? "/dashboard" : "/create-ship";
}
