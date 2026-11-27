export interface ZipEntryNative {
  name: string;   // zip 内相对路径
  size: number;   // uncompressed size
  offset: number; // local header 偏移
}

export const listZipEntries: (zipPath: string) => ZipEntryNative[];
export const extractEntry: (zipPath: string, offset: number, destPath: string) => boolean;
export const whisperLoad: (modelPath: string) => boolean;
export const whisperLoaded: () => boolean;
export const whisperTranscribe: (wavPath: string, language: string) => string;
