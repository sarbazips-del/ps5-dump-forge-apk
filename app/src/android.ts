// Android-specific helpers (SAF storage picker, persisted folder permissions, notifications).
// Uses `transport.call` (never imports @tauri-apps directly) so `build:http` stays Tauri-free.

import { transport } from "forge-transport";
import { getChoice } from "./i18n";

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

export interface AndroidText {
  addFolderSaf: string;
  pickFileSaf: string;
  storageTitle: string;
  storageHint: string;
  grantedFolders: string;
  noGrants: string;
  forget: string;
  appSettings: string;
  notifications: string;
  notificationsOn: string;
  notificationsAsk: string;
  allFilesTitle: string;
  allFilesGranted: string;
  allFilesGrant: string;
  allFilesHint: string;
  safNoDirectPath: string;
  deviceLabel: string;
}

const EN_TEXT: AndroidText = {
  addFolderSaf: "Add folder (SAF)",
  pickFileSaf: "Pick file (SAF)",
  storageTitle: "Android storage & permissions",
  storageHint: "Use SAF to grant persistent access to internal folders, SD cards, or USB OTG drives. App-specific storage works without extra permissions.",
  grantedFolders: "Granted SAF folders",
  noGrants: "No external folders granted yet.",
  forget: "Remove",
  appSettings: "App settings",
  notifications: "Job notifications",
  notificationsOn: "Allowed",
  notificationsAsk: "Allow",
  allFilesTitle: "All files access",
  allFilesGranted: "Allowed",
  allFilesGrant: "Grant access",
  allFilesHint: "Enables direct browsing, opening, editing, converting, and managing .fpkg/.pkg/.exfat/.ffpkg/.ffpfs/.ffpfsc files anywhere on storage.",
  safNoDirectPath: "This document provider did not expose a direct path. Choose a folder on internal storage, SD card, or USB OTG.",
  deviceLabel: "Android device",
};

const FA_TEXT: AndroidText = {
  addFolderSaf: "افزودن پوشه (SAF)",
  pickFileSaf: "انتخاب فایل (SAF)",
  storageTitle: "حافظه و مجوزهای اندروید",
  storageHint: "با SAF دسترسی ماندگار به پوشه‌های حافظه داخلی، کارت SD یا USB OTG بدهید. پوشهٔ اختصاصی برنامه بدون مجوز اضافه کار می‌کند.",
  grantedFolders: "پوشه‌های مجاز SAF",
  noGrants: "هنوز پوشهٔ خارجی اضافه نشده است.",
  forget: "حذف",
  appSettings: "تنظیمات برنامه",
  notifications: "اعلان کارها",
  notificationsOn: "مجاز",
  notificationsAsk: "اجازه دادن",
  allFilesTitle: "دسترسی به همهٔ فایل‌ها",
  allFilesGranted: "مجاز",
  allFilesGrant: "دادن مجوز",
  allFilesHint: "امکان مرور، باز کردن، ویرایش، تبدیل و مدیریت مستقیم فایل‌های .fpkg / .pkg / .exfat / .ffpkg / .ffpfs / .ffpfsc در کل حافظه.",
  safNoDirectPath: "این ارائه‌دهندهٔ سند مسیر مستقیم برنگرداند. پوشه‌ای از حافظه داخلی، کارت SD یا USB OTG انتخاب کنید.",
  deviceLabel: "دستگاه اندروید",
};

const AR_TEXT: AndroidText = {
  addFolderSaf: "إضافة مجلد (SAF)",
  pickFileSaf: "اختيار ملف (SAF)",
  storageTitle: "التخزين والأذونات في أندرويد",
  storageHint: "استخدم SAF لمنح وصول دائم إلى مجلدات التخزين الداخلي أو بطاقة SD أو USB OTG. يعمل مجلد التطبيق دون أذونات إضافية.",
  grantedFolders: "مجلدات SAF الممنوحة",
  noGrants: "لم تتم إضافة مجلدات خارجية بعد.",
  forget: "إزالة",
  appSettings: "إعدادات التطبيق",
  notifications: "إشعارات المهام",
  notificationsOn: "مسموح",
  notificationsAsk: "السماح",
  allFilesTitle: "الوصول إلى جميع الملفات",
  allFilesGranted: "مسموح",
  allFilesGrant: "منح الإذن",
  allFilesHint: "يتيح تصفح وفتح وتحرير وتحويل وإدارة ملفات .fpkg / .pkg / .exfat / .ffpkg / .ffpfs / .ffpfsc مباشرةً في كامل التخزين.",
  safNoDirectPath: "لم يعرض مزود المستندات مسارًا مباشرًا. اختر مجلدًا على التخزين الداخلي أو بطاقة SD أو USB OTG.",
  deviceLabel: "جهاز أندرويد",
};

export function androidText(): AndroidText {
  const lang = getChoice();
  if (lang === "fa") return FA_TEXT;
  if (lang === "ar") return AR_TEXT;
  return EN_TEXT;
}
