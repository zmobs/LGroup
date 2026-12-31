/**
 * 附件沙箱缓存 LRU 纯逻辑（不依赖任何 @kit 模块，供本地测试引用）。
 */

export interface HubCacheEntry {
  id: string;
  path: string;
  size: number;
  lastUsed: number;
}

export function hubCacheTotalBytes(entries: HubCacheEntry[]): number {
  let total = 0;
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].size > 0) {
      total += entries[i].size;
    }
  }
  return total;
}

export function hubCacheEvictionPlan(
  entries: HubCacheEntry[],
  incomingBytes: number,
  maxBytes: number,
  maxEntries: number,
  protectId: string
): HubCacheEntry[] {
  const candidates: HubCacheEntry[] = [];
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].id !== protectId) {
      candidates.push(entries[i]);
    }
  }
  candidates.sort((a: HubCacheEntry, b: HubCacheEntry): number => {
    if (a.lastUsed !== b.lastUsed) {
      return a.lastUsed - b.lastUsed;
    }
    if (a.id < b.id) {
      return -1;
    }
    return a.id > b.id ? 1 : 0;
  });
  const plan: HubCacheEntry[] = [];
  let total = hubCacheTotalBytes(entries) + incomingBytes;
  let count = entries.length + 1;
  let cursor = 0;
  while (cursor < candidates.length &&
    (total > maxBytes || count > maxEntries)) {
    const victim = candidates[cursor];
    plan.push(victim);
    total -= victim.size > 0 ? victim.size : 0;
    count -= 1;
    cursor++;
  }
  return plan;
}

export function hubCacheTouch(entries: HubCacheEntry[], id: string, nowMs: number): HubCacheEntry[] {
  const next: HubCacheEntry[] = [];
  for (let i = 0; i < entries.length; i++) {
    const entry = entries[i];
    if (entry.id === id) {
      const updated: HubCacheEntry = {
        id: entry.id,
        path: entry.path,
        size: entry.size,
        lastUsed: nowMs
      };
      next.push(updated);
    } else {
      next.push({
        id: entry.id,
        path: entry.path,
        size: entry.size,
        lastUsed: entry.lastUsed
      });
    }
  }
  return next;
}
