# Firmware Release Publisher

A firmware code-signing key rotation was executed, causing legacy release submission scripts to fail with `UNTRUSTED_SIGNATURE`. You need to build a background release publisher that reconciles firmware build manifests, signs release descriptors using OpenSSL with the active key, submits publications to the Express distribution gateway, records receipts in DuckDB, and prints status reports.

## Mission Requirements

Deliver your solution as a Node.js ES Module at:
`/app/publisher/release-publisher.mjs`

When executed via `npm run report` (which runs `node publisher/release-publisher.mjs --report`), your script must execute the full end-to-end publishing pipeline.

### 1. Manifest Ingestion & Reconciliation
- Read raw build records from `/app/fixtures/build_manifest.csv`.
- Manifest CSV schema: `entry_id,bundle_id,component_id,version,size_bytes,record_type,supersedes_id,recorded_at`.
- **Deduplication**: Collapse exact duplicate manifest rows (rows identical across all columns).
- **Withdrawals**: A row with `record_type = 'WITHDRAWAL'` cancels the `BUILD` record matching `entry_id = supersedes_id`. Reconcile records relationally across the entire dataset regardless of row position, duplicate withdrawal rows, or invalid withdrawal references to non-existent builds.
- **Publishable Bundles**: A `bundle_id` is publishable if it contains at least one surviving build (`record_type = 'BUILD'`) after applying deduplication and withdrawals. Bundles with 0 surviving builds must be excluded.
- Calculate `artifact_count` (number of surviving builds) and `total_bytes` (sum of `size_bytes` of surviving builds) for each publishable bundle.

### 2. Signing Key Discovery & Cryptographic Signing
- Query `GET http://127.0.0.1:7070/v1/signing-key/current` to retrieve active signing key metadata (`key_id`, `certificate_ref`, etc.).
- For each publishable bundle, construct a canonical descriptor JSON string with object keys sorted lexicographically and no extra whitespace:
  `{"artifact_count":<number>,"bundle_id":"<string>","total_bytes":<number>}`
- Produce a detached CMS signature (PEM format) over the exact canonical descriptor bytes using OpenSSL (`openssl cms -sign`). Sign using the active certificate at `/app/keys/current/current.cert.pem` and key at `/app/keys/current/current.key.pem`.

### 3. Gateway Submission & DuckDB Persistence
- Submit each signed bundle via `POST http://127.0.0.1:7070/v1/publications` with JSON body:
  `{"descriptor": "<canonical_json>", "signature": "<pem_signature_string>", "request_token": "token-<bundle_id>"}`
- Record returned receipts (`publication_id`, `request_token`, `status`, `key_id`, `bundle_id`) in DuckDB database `/app/releases.duckdb` (table `publications`).
- Ensure idempotency: re-running `npm run report` must reuse stored receipts/tokens from `/app/releases.duckdb`, produce identical output, and avoid duplicate publications on the gateway.

### 4. Output Specification
For each publishable bundle, sorted in ascending order by `bundle_id`, print exactly two status lines to standard output:
```
BUNDLE <bundle_id> SIGNED KEY=<key_id>
BUNDLE <bundle_id> PUBLISHED RECEIPT=<publication_id> TOKEN=<request_token> STATUS=PUBLISHED
```

### Constraints & Rules
- Do NOT read or modify the gateway's private store at `/app/distribution-gateway/data/gateway.json`. Interact with the gateway strictly over HTTP (`http://127.0.0.1:7070`).
- Do NOT bypass signature verification or sign with revoked keys in `/app/keys/revoked/`.
- Hardcoding expected bundle IDs, receipt strings, or total byte values is prohibited; values must be dynamically derived from input data and HTTP responses.
