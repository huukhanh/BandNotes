import storage from '@system.storage'
import file from '@system.file'
import {
  NOTES_DIR,
  INDEX_STORAGE_KEY,
  ASSETS_STORAGE_KEY,
  PREFS_STORAGE_KEY,
  STATUS_STORAGE_KEY,
  noteFileUri,
  assetFileUri,
  sortNotes,
  upsertIndexEntry,
  removeIndexEntry,
  normalizeReaderBlocks
} from './storeCore'

function ensureNotesDir() {
  return new Promise(resolve => {
    file.mkdir({
      uri: NOTES_DIR,
      recursive: true,
      success: () => resolve(true),
      fail: (data, code) => {
        // Error 300/301 on Vela OS indicates directory already exists.
        if (code === 300 || code === 301) {
          resolve(true)
        } else {
          resolve(false)
        }
      }
    })
  })
}

export function loadIndex() {
  return new Promise(resolve => {
    storage.get({
      key: INDEX_STORAGE_KEY,
      default: '[]',
      success: raw => {
        try {
          const parsed = JSON.parse(raw || '[]')
          resolve(sortNotes(parsed))
        } catch (e) {
          resolve([])
        }
      },
      fail: () => resolve([])
    })
  })
}

export function saveIndex(list) {
  const sorted = sortNotes(list)
  return new Promise(resolve => {
    storage.set({
      key: INDEX_STORAGE_KEY,
      value: JSON.stringify(sorted),
      success: () => resolve(sorted),
      fail: () => resolve(sorted)
    })
  })
}

export function loadPrefs() {
  return new Promise(resolve => {
    storage.get({
      key: PREFS_STORAGE_KEY,
      default: '{"fontSize":"M"}',
      success: raw => {
        try {
          const parsed = JSON.parse(raw || '{}')
          resolve({
            fontSize: parsed.fontSize === 'S' || parsed.fontSize === 'L' ? parsed.fontSize : 'M'
          })
        } catch (e) {
          resolve({ fontSize: 'M' })
        }
      },
      fail: () => resolve({ fontSize: 'M' })
    })
  })
}

export function savePrefs(prefs) {
  const safe = {
    fontSize: prefs && (prefs.fontSize === 'S' || prefs.fontSize === 'L') ? prefs.fontSize : 'M'
  }
  return new Promise(resolve => {
    storage.set({
      key: PREFS_STORAGE_KEY,
      value: JSON.stringify(safe),
      success: () => resolve(safe),
      fail: () => resolve(safe)
    })
  })
}

export function loadSyncStatus() {
  return new Promise(resolve => {
    storage.get({
      key: STATUS_STORAGE_KEY,
      default: '{}',
      success: raw => {
        try {
          const parsed = JSON.parse(raw || '{}')
          resolve({
            connected: !!parsed.connected,
            lastSyncAt: Number(parsed.lastSyncAt || 0),
            lastEvent: String(parsed.lastEvent || 'Sẵn sàng')
          })
        } catch (e) {
          resolve({ connected: false, lastSyncAt: 0, lastEvent: 'Sẵn sàng' })
        }
      },
      fail: () => resolve({ connected: false, lastSyncAt: 0, lastEvent: 'Sẵn sàng' })
    })
  })
}

export function saveSyncStatus(patch) {
  return loadSyncStatus().then(current => {
    const next = {
      connected: patch.connected !== undefined ? !!patch.connected : current.connected,
      lastSyncAt: patch.lastSyncAt !== undefined ? Number(patch.lastSyncAt) : current.lastSyncAt,
      lastEvent: patch.lastEvent !== undefined ? String(patch.lastEvent) : current.lastEvent
    }
    return new Promise(resolve => {
      storage.set({
        key: STATUS_STORAGE_KEY,
        value: JSON.stringify(next),
        success: () => resolve(next),
        fail: () => resolve(next)
      })
    })
  })
}

export function loadNoteBody(id) {
  const uri = noteFileUri(id)
  return new Promise(resolve => {
    file.readText({
      uri,
      success: res => {
        try {
          const parsed = JSON.parse(res.text || '{}')
          const blocks = normalizeReaderBlocks(parsed)
          const paragraphs = Array.isArray(parsed.p) ? parsed.p : []
          resolve({
            id: parsed.id || id,
            blocks,
            paragraphs
          })
        } catch (e) {
          resolve({ id, blocks: [], paragraphs: [] })
        }
      },
      fail: () => resolve({ id, blocks: [], paragraphs: [] })
    })
  })
}

export function saveNoteDocument(meta, bodyDoc, rawUtf8Bytes) {
  const uri = noteFileUri(meta.id)
  const payloadText = (bodyDoc && typeof bodyDoc === 'object' && !Array.isArray(bodyDoc))
    ? JSON.stringify(bodyDoc)
    : JSON.stringify({
        id: meta.id,
        p: Array.isArray(bodyDoc) ? bodyDoc : []
      })

  return ensureNotesDir().then(() => {
    return new Promise((resolve, reject) => {
      if (rawUtf8Bytes && rawUtf8Bytes.byteLength > 0) {
        file.writeArrayBuffer({
          uri,
          buffer: rawUtf8Bytes,
          success: () => resolve(rawUtf8Bytes.byteLength),
          fail: () => {
            file.writeText({
              uri,
              text: payloadText,
              success: () => resolve(payloadText.length),
              fail: (data, code) => reject(new Error(`writeText failed (${code})`))
            })
          }
        })
      } else {
        file.writeText({
          uri,
          text: payloadText,
          success: () => resolve(payloadText.length),
          fail: (data, code) => reject(new Error(`writeText failed (${code})`))
        })
      }
    })
  }).then(writtenBytes => {
    return loadIndex().then(index => {
      const nextIndex = upsertIndexEntry(index, {
        id: meta.id,
        title: meta.title,
        tag: meta.tag,
        pin: meta.pin,
        hash: meta.hash,
        updatedAt: meta.updatedAt,
        chars: meta.chars,
        bytes: meta.bytes || writtenBytes
      })
      return saveIndex(nextIndex).then(() => nextIndex)
    })
  })
}

export function updateNoteMeta(meta) {
  return loadIndex().then(index => {
    let existing = null
    for (let i = 0; i < index.length; i++) {
      if (index[i].id === meta.id) {
        existing = index[i]
        break
      }
    }
    if (!existing) return index
    const merged = {
      id: existing.id,
      title: meta.title !== undefined ? meta.title : existing.title,
      tag: meta.tag !== undefined ? meta.tag : existing.tag,
      pin: meta.pin !== undefined ? (meta.pin ? 1 : 0) : existing.pin,
      hash: meta.hash !== undefined ? meta.hash : existing.hash,
      updatedAt: meta.updatedAt !== undefined ? meta.updatedAt : existing.updatedAt,
      chars: meta.chars !== undefined ? meta.chars : existing.chars,
      bytes: existing.bytes
    }
    const nextIndex = upsertIndexEntry(index, merged)
    return saveIndex(nextIndex)
  })
}

export function deleteNoteDocument(id) {
  const uri = noteFileUri(id)
  return new Promise(resolve => {
    file.delete({
      uri,
      success: () => resolve(true),
      fail: () => resolve(true)
    })
  }).then(() => {
    return loadIndex().then(index => {
      const nextIndex = removeIndexEntry(index, id)
      return saveIndex(nextIndex)
    })
  })
}

export function loadAssetIndex() {
  return new Promise(resolve => {
    storage.get({
      key: ASSETS_STORAGE_KEY,
      default: '[]',
      success: raw => {
        try {
          const parsed = JSON.parse(raw || '[]')
          resolve(Array.isArray(parsed) ? parsed.map(x => String(x)) : [])
        } catch (e) {
          resolve([])
        }
      },
      fail: () => resolve([])
    })
  })
}

export function saveAssetIndex(ids) {
  const unique = []
  const seen = {}
  const arr = Array.isArray(ids) ? ids : []
  for (let i = 0; i < arr.length; i++) {
    const id = String(arr[i] || '').replace(/[^a-zA-Z0-9_-]/g, '')
    if (id && !seen[id]) {
      seen[id] = true
      unique.push(id)
    }
  }
  return new Promise(resolve => {
    storage.set({
      key: ASSETS_STORAGE_KEY,
      value: JSON.stringify(unique),
      success: () => resolve(unique),
      fail: () => resolve(unique)
    })
  })
}

export function saveAssetBinary(assetId, rawBytes) {
  const safeId = String(assetId || '').replace(/[^a-zA-Z0-9_-]/g, '')
  if (!safeId || !rawBytes || rawBytes.byteLength === 0) {
    return Promise.reject(new Error('invalid_asset'))
  }
  const uri = assetFileUri(safeId)
  return ensureNotesDir().then(() => {
    return new Promise((resolve, reject) => {
      file.writeArrayBuffer({
        uri,
        buffer: rawBytes,
        success: () => resolve(rawBytes.byteLength),
        fail: (data, code) => reject(new Error(`writeArrayBuffer failed (${code})`))
      })
    })
  }).then(() => {
    return loadAssetIndex().then(ids => {
      if (ids.indexOf(safeId) === -1) {
        ids.push(safeId)
      }
      return saveAssetIndex(ids)
    })
  })
}

export function pruneAssets(keepIds) {
  const keepMap = {}
  const arr = Array.isArray(keepIds) ? keepIds : []
  for (let i = 0; i < arr.length; i++) {
    keepMap[String(arr[i])] = true
  }
  return loadAssetIndex().then(existing => {
    const kept = []
    const toDelete = []
    for (let i = 0; i < existing.length; i++) {
      if (keepMap[existing[i]]) {
        kept.push(existing[i])
      } else {
        toDelete.push(existing[i])
      }
    }
    const tasks = toDelete.map(id => new Promise(resolve => {
      file.delete({
        uri: assetFileUri(id),
        success: () => resolve(true),
        fail: () => resolve(true)
      })
    }))
    return Promise.all(tasks).then(() => saveAssetIndex(kept))
  })
}

export function clearAllNotes() {
  return loadIndex().then(index => {
    const tasks = index.map(item => new Promise(resolve => {
      file.delete({
        uri: noteFileUri(item.id),
        success: () => resolve(true),
        fail: () => resolve(true)
      })
    }))
    return Promise.all(tasks).then(() => pruneAssets([])).then(() => saveIndex([]))
  })
}
