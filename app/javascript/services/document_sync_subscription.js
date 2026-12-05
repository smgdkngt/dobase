// Subscription parameters and wiring for DocumentSyncChannel. Every editor
// sends its schema version so an editor opened before a deploy (without new
// TipTap extensions, or with no version at all) is refused before it can drop
// unknown nodes from the shared Yjs copy.

/**
 * @param {number} documentId
 * @param {number | string} schemaVersion
 * @returns {{ channel: string, document_id: number, schema_version: number | string }}
 */
export function documentSyncParams(documentId, schemaVersion) {
  return { channel: "DocumentSyncChannel", document_id: documentId, schema_version: schemaVersion }
}

/**
 * @param {{ subscriptions: { create: (params: Record<string, unknown>, callbacks: Record<string, unknown>) => any } }} consumer
 * @param {{ documentId: number, schemaVersion: number | string, onReceive: (data: any) => void, onRejected: () => void }} options
 */
export function subscribeDocumentSync(consumer, { documentId, schemaVersion, onReceive, onRejected }) {
  return consumer.subscriptions.create(
    documentSyncParams(documentId, schemaVersion),
    {
      received: (/** @type {any} */ data) => onReceive(data),
      rejected: () => onRejected()
    }
  )
}
