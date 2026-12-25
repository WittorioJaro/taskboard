import { get, ref, set, type Database } from "firebase/database";
import { useEffect, useState } from "react";
import { newID, type TaskAttachment } from "./types";

/**
 * Snapshots only carry an image's name. The image itself is stored once at
 * taskboardAttachments/OWNER/ID and never changes, so this device caches it.
 */
const CACHE = "taskboard-attachments-v1";
const MAX_SIDE = 2_000;
const MAX_BYTES = 7_000_000; // Realtime Database rejects strings over 10 MB, and base64 adds a third.
const EXTENSIONS: Record<string, string> = { "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp" };

type Cloud = { database: Database; ownerID: string };
let cloud: Cloud | null = null;
const urls = new Map<string, string>();

export function connectAttachments(next: Cloud | null): void {
  cloud = next;
}

/** Signing out must not leave images behind. */
export async function clearAttachmentCache(): Promise<void> {
  if ("caches" in window) await caches.delete(CACHE);
}

const imageRef = ({ database, ownerID }: Cloud, id: string) => ref(database, `taskboardAttachments/${ownerID}/${id.toUpperCase()}`);
const cacheKey = (id: string) => `/attachments/${id.toUpperCase()}`;

const mimeType = (fileName: string) => {
  const extension = fileName.split(".").pop()?.toLowerCase().replace("jpeg", "jpg");
  return Object.keys(EXTENSIONS).find((type) => EXTENSIONS[type] === extension) ?? "image/png";
};

async function remember(id: string, blob: Blob): Promise<string> {
  const url = URL.createObjectURL(blob);
  urls.set(id, url);
  try {
    await (await caches.open(CACHE)).put(cacheKey(id), new Response(blob));
  } catch {
    // Without a cache the image is downloaded again next time.
  }
  return url;
}

async function load({ id, fileName }: TaskAttachment): Promise<string | null> {
  const known = urls.get(id);
  if (known) return known;
  const cached = "caches" in window ? await caches.match(cacheKey(id), { cacheName: CACHE }) : undefined;
  if (cached) {
    const url = URL.createObjectURL(await cached.blob());
    urls.set(id, url);
    return url;
  }
  if (!cloud) return null;
  const data = (await get(imageRef(cloud, id))).val() as { data?: string } | null;
  if (!data?.data) return null;
  const blob = await (await fetch(`data:${mimeType(fileName)};base64,${data.data}`)).blob();
  return remember(id, blob);
}

/** The image's URL, or null until it has reached the cloud. */
export function useAttachmentURL(attachment: TaskAttachment): string | null {
  const [url, setURL] = useState<string | null>(urls.get(attachment.id) ?? null);
  useEffect(() => {
    if (url) return;
    let timer: number | undefined;
    let stopped = false;
    const attempt = async () => {
      const found = await load(attachment).catch(() => null);
      if (stopped) return;
      if (found) setURL(found);
      else timer = window.setTimeout(attempt, 10_000);
    };
    void attempt();
    return () => {
      stopped = true;
      window.clearTimeout(timer);
    };
  }, [attachment.id, url]);
  return url;
}

/** Phone photos are far larger than an agent or a thumbnail needs. */
async function prepare(file: Blob): Promise<Blob> {
  if (file.size <= 1_000_000 && file.type in EXTENSIONS) return file;
  const bitmap = await createImageBitmap(file);
  const scale = Math.min(1, MAX_SIDE / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(bitmap.width * scale);
  canvas.height = Math.round(bitmap.height * scale);
  const context = canvas.getContext("2d")!;
  context.fillStyle = "#fff"; // JPEG has no transparency.
  context.fillRect(0, 0, canvas.width, canvas.height);
  context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close();
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/jpeg", 0.88));
  if (!blob) throw new Error("That image could not be read.");
  return blob;
}

function base64(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(",")[1] ?? "");
    reader.onerror = () => reject(new Error("That image could not be read."));
    reader.readAsDataURL(blob);
  });
}

export async function uploadImage(file: Blob): Promise<TaskAttachment> {
  if (!cloud) throw new Error("Sign in to sync before adding images.");
  if (!navigator.onLine) throw new Error("Adding images needs a connection.");
  const blob = await prepare(file).catch(() => { throw new Error("That image could not be read."); });
  if (blob.size > MAX_BYTES) throw new Error("That image is larger than 7 MB.");
  const id = newID();
  const attachment = { id, fileName: `image-${id.toLowerCase()}.${EXTENSIONS[blob.type] ?? "png"}`, path: "" };
  try {
    await set(imageRef(cloud, id), { fileName: attachment.fileName, data: await base64(blob) });
  } catch (error) {
    throw new Error(/permission/i.test(String(error))
      ? "Firebase refused the image. Publish the updated database rules first."
      : "The image could not be uploaded. Try again.");
  }
  await remember(id, blob);
  return attachment;
}
