# Author Notes — Firmware Release Publisher Task

**Task Name:** Firmware Release Publisher  
**Author:** Hurix Engineering Assessment  
**Category:** Security / API Integration / Database Interaction / Cryptography  

---

## 1. Design Overview & Objectives

The **Firmware Release Publisher** evaluation task measures an AI coding agent's ability to operate in a realistic, multi-layer engineering environment. Modern software supply chains require background automation scripts to safely handle key rotations, database reconciliation, cryptographic signing via CLI tools, and HTTP service integration with strict idempotency guarantees.

This task dropped the AI agent into an environment where firmware code-signing keys were rotated, rendering legacy release submissions invalid (`UNTRUSTED_SIGNATURE`). The agent must author `/app/publisher/release-publisher.mjs` from a written mission brief (`instruction.md`) without step-by-step hints.

### Key Competencies Evaluated
1. **Relational Data Reconciliation (SQL & DuckDB)**: Cleaningflat-file manifest rows, filtering out superseded/withdrawn builds, collapsing exact duplicates, and aggregating metrics per release bundle.
2. **Cryptographic Key Management & OpenSSL CLI Integration**: Interacting with active X.509 keypairs and producing detached OpenSSL CMS signatures over exact canonical JSON byte payloads.
3. **HTTP Integration & Idempotency**: Querying discovery endpoints, submitting signed descriptors, handling receipts, and persisting state to prevent duplicate submissions.
4. **Deterministic Output & Local Persistence**: Storing receipts in DuckDB (`/app/releases.duckdb`) and producing deterministic standard output lines matching expected snapshots.

---

## 2. Documented Traps & Punished Failure Modes

To ensure strong AI models are genuinely challenged and cannot pass via superficial hacks, multiple deliberate traps were engineered into the manifest dataset and verification suite. Every trap is governed by an explicit rule in `instruction.md` so that difficulty stems from technical execution rather than specification ambiguity.

| Trap / Edge Case | Mechanism in Dataset / Environment | Punished Failure Mode |
| :--- | :--- | :--- |
| **Rotated vs. Revoked Key** | `/app/keys/revoked/` and `/app/keys/current/` both exist. Signing with revoked key returns `UNTRUSTED_SIGNATURE`. | Punishes hardcoding key paths or failing to query `GET /v1/signing-key/current`. |
| **Exact Duplicate CSV Rows** | `build_manifest.csv` contains byte-identical duplicate rows (e.g. `MFR-0001` repeated). | Punishes naive SQL queries without `SELECT DISTINCT` or set deduplication (causes inflated artifact counts and byte sums). |
| **Out-of-Order Withdrawals** | A `WITHDRAWAL` record (`MFR-0038`) is placed *before* the `BUILD` record (`MFR-0039`) it supersedes. | Punishes single-pass, line-by-line sequential processing that fails to perform global set reconciliation. |
| **Duplicate & Invalid Withdrawals** | Contains duplicate withdrawal records (`MFR-0006`) and withdrawals targeting non-existent builds (`MFR-9999`). | Punishes fragile deletion/joining logic or incorrect counting of withdrawal events. |
| **Completely Withdrawn Bundles** | Bundle `BND-104` has 100% of its builds withdrawn, yielding 0 surviving artifacts. | Punishes failing to exclude empty bundles or emitting `BUNDLE BND-104` with zero totals. |
| **Canonical JSON Ordering** | OpenSSL CMS signs exact descriptor bytes. Object keys must be sorted alphabetically with no spaces (`{"artifact_count":N,"bundle_id":"...","total_bytes":N}`). | Punishes non-canonical JSON serialization (e.g., pretty-printing or un-sorted keys causing `UNTRUSTED_SIGNATURE`). |
| **Idempotency & DB Persistence** | `releases.duckdb` stores tokens (`token-<bundle_id>`). Re-running `npm run report` reuses receipts. | Punishes scripts that re-submit publications on repeat runs or fail to populate DuckDB. |

---

## 3. Verification & 0/1 Reward Validation

The grading machine (`tests/test.sh` + `tests/test_outputs.py`) operates in shared environment mode and writes a binary `0` or `1` to `/logs/verifier/reward.txt`.

### Validation Results

1. **Negative Control (No Solution / Broken Solution)**:
   - On a freshly initialized container without `publisher/release-publisher.mjs` or with a publisher that signs using the revoked key, `pytest` fails on `test_publisher_script_exists` or `test_report_stdout_matches_expected`.
   - `test.sh` captures pytest exit code 1 and writes `0` to `/logs/verifier/reward.txt`.

2. **Positive Control (Reference Solution)**:
   - Executing `bash solution/publish.sh` authors `publisher/release-publisher.mjs` and runs `npm run report`.
   - Reconciles manifest data using DuckDB, signs canonical descriptors with `keys/current/current.key.pem`, posts to Express gateway, and persists receipts in `releases.duckdb`.
   - Running `bash tests/test.sh` passes all 7 verifier tests and writes `1` to `/logs/verifier/reward.txt`.

### Anti-Cheating & Integrity Guardrails
- **Independent Recomputation**: `test_outputs.py` independently parses `fixtures/build_manifest.csv` using Python set logic and queries the gateway endpoints directly to verify signatures and descriptors match ground truth.
- **Masked Non-Deterministic Receipts**: Stdout comparison masks `RECEIPT=pub_<hex>` values, preventing agents from passing via hardcoded dummy receipt strings while strictly checking formatting and bundle order.
- **Boundary Enforcement**: Verifies HTTP interaction only; direct edits to the gateway's private store (`distribution-gateway/data/gateway.json`) or code tampering break verifier assertion checks.

---

## 4. Future Improvements & Extensions

With additional development time, the task environment could be further enhanced by:
1. **Multi-Key Trust Chains & CA Verification**: Introducing multi-tier certificate chains where the publisher must resolve intermediate CAs provided by the gateway discovery endpoint.
2. **Streaming & Large Manifest Batching**: Scaling `build_manifest.csv` to millions of rows to test streaming SQL ingestion and memory-bounded OpenSSL operations.
3. **Transient Network Faults & Exponential Backoff**: Adding simulated HTTP 503 retry semantics to the Express gateway to evaluate agent resilience and retry logic.
