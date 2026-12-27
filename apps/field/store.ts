// Small IndexedDB store for the field app: an outbox of actions waiting to be
// sent, and a cache of what the app last downloaded (sites, leave, entries).
const DB = 'uinmgm-field';
const VERSION = 1;

export type OutboxItem = {
  id: string;                 // same id the server stores, so a retry never doubles
  kind: 'punch' | 'leave' | 'fault' | 'start' | 'work' | 'log' | 'incident' | 'photo' | 'patrol' | 'stock' | 'checkin' | 'bcp' | 'count';
  user_id: string;            // only sent while this same person is signed in
  args: Record<string, unknown>;
  created_at: string;
  tries: number;
  error?: string;             // set when the server refused it (a rule, not the network)
  blob?: Blob;                // a photo waiting to upload
  label?: string;             // what the person sees in the waiting list
};

function open(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB, VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains('outbox')) db.createObjectStore('outbox', { keyPath: 'id' });
      if (!db.objectStoreNames.contains('cache')) db.createObjectStore('cache');
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function tx<T>(store: string, mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  const db = await open();
  return new Promise((resolve, reject) => {
    const r = fn(db.transaction(store, mode).objectStore(store));
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}

export const outbox = {
  // oldest first, so a photo is sent after the job or report it belongs to
  all: async () => (await tx<OutboxItem[]>('outbox', 'readonly', (s) => s.getAll() as IDBRequest<OutboxItem[]>))
    .sort((a, b) => a.created_at.localeCompare(b.created_at)),
  put: (item: OutboxItem) => tx('outbox', 'readwrite', (s) => s.put(item)),
  remove: (id: string) => tx('outbox', 'readwrite', (s) => s.delete(id)),
};

export const cache = {
  get: <T>(key: string) => tx<T | undefined>('cache', 'readonly', (s) => s.get(key) as IDBRequest<T | undefined>),
  set: (key: string, value: unknown) => tx('cache', 'readwrite', (s) => s.put(value, key)),
  clear: () => tx('cache', 'readwrite', (s) => s.clear()),
};
