// Android-specific helpers (SAF storage picker, persisted folder permissions, notifications).
// Uses `transport.call` (never imports @tauri-apps directly) so `build:http` stays Tauri-free.

import { transport } from "forge-transport";
import { msg } from "./i18n";

export interface SafGrant {
  uri: string;
  name: string;
  path: string;
  persisted: boolean;
}

export interface AndroidStorageInfo {
  internalPath: string;
  primaryExternalFiles: string;
  externalFilesDirs: string[];
  primaryStorage: string;
  removableVolumes: string[];
  safGrants: SafGrant[];
  notificationsGranted: boolean;
  allFilesGranted?: boolean;
  apiLevel: number;
  deviceModel: string;
}

export interface SafFolderResult {
  cancelled: boolean;
  uri?: string;
  name?: string;
  path?: string;
  persisted?: boolean;
  directAccess?: boolean;
}

export interface SafFileResult {
  cancelled: boolean;
  uri?: string;
  name?: string;
  path?: string;
  size?: number;
  isFd?: boolean;
}

let detectedAndroid: boolean | null = null;

export function setAndroidOs(isAndroid: boolean): void {
  detectedAndroid = isAndroid;
}

export function isAndroid(): boolean {
  if (transport.web) return false;
  if (detectedAndroid !== null) return detectedAndroid;
  return typeof navigator !== "undefined" && /Android/i.test(navigator.userAgent);
}

export async function androidStorageInfo(): Promise<AndroidStorageInfo | null> {
  if (!isAndroid()) return null;
  try {
    return await transport.call<AndroidStorageInfo | null>("android_storage_info");
  } catch {
    return null;
  }
}

export async function androidPickFolder(): Promise<SafFolderResult> {
  return transport.call<SafFolderResult>("android_pick_folder");
}

export async function androidPickFile(extensions?: string[]): Promise<SafFileResult> {
  return transport.call<SafFileResult>("android_pick_file", { extensions });
}

export async function androidForgetSafUri(uri: string): Promise<void> {
  await transport.call("android_forget_saf_uri", { uri });
}

export async function androidOpenAppSettings(): Promise<void> {
  await transport.call("android_open_app_settings");
}

export async function androidRequestNotifications(): Promise<boolean> {
  try {
    const r = await transport.call<{ granted?: boolean } | null>("android_request_notifications");
    return r?.granted === true;
  } catch {
    return false;
  }
}

export async function androidRequestAllFiles(): Promise<{ granted: boolean; opened: boolean }> {
  try {
    const r = await transport.call<{ granted?: boolean; opened?: boolean } | null>(
      "android_request_all_files",
    );
    return { granted: r?.granted === true, opened: r?.opened === true };
  } catch {
    return { granted: false, opened: false };
  }
}

export type AndroidText = ReturnType<typeof msg>["android"];

export function androidText(): AndroidText {
  return msg().android;
}
