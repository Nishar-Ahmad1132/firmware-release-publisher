#!/bin/bash
set -e

# Solution entrypoint for Firmware Release Publisher
# Executes the reference publisher module via npm run report

mkdir -p /app/publisher

cat << 'EOF' > /app/publisher/release-publisher.mjs
import duckdb from 'duckdb';
import fs from 'fs';
import path from 'path';
import os from 'os';
import { execFileSync } from 'child_process';

function runQuery(db, query, params = []) {
  return new Promise((resolve, reject) => {
    db.all(query, ...params, (err, rows) => {
      if (err) return reject(err);
      resolve(rows);
    });
  });
}

function execQuery(db, query) {
  return new Promise((resolve, reject) => {
    db.exec(query, (err) => {
      if (err) return reject(err);
      resolve();
    });
  });
}

async function main() {
  const dbPath = fs.existsSync('/app') ? '/app/releases.duckdb' : path.resolve(process.cwd(), 'releases.duckdb');
  const manifestPath = fs.existsSync('/app/fixtures/build_manifest.csv')
    ? '/app/fixtures/build_manifest.csv'
    : path.resolve(process.cwd(), 'environment/fixtures/build_manifest.csv');

  const db = new duckdb.Database(dbPath);

  await execQuery(db, `
    CREATE TABLE IF NOT EXISTS publications (
      bundle_id VARCHAR PRIMARY KEY,
      request_token VARCHAR,
      publication_id VARCHAR,
      key_id VARCHAR,
      status VARCHAR
    );
  `);

  const reconciliationQuery = `
    WITH raw_manifest AS (
      SELECT DISTINCT * FROM read_csv_auto('${manifestPath.replace(/\\/g, '/')}')
    ),
    withdrawals AS (
      SELECT supersedes_id FROM raw_manifest WHERE record_type = 'WITHDRAWAL' AND supersedes_id IS NOT NULL AND supersedes_id != ''
    ),
    active_builds AS (
      SELECT * FROM raw_manifest WHERE record_type = 'BUILD' AND entry_id NOT IN (SELECT supersedes_id FROM withdrawals)
    )
    SELECT
      bundle_id,
      CAST(COUNT(*) AS INTEGER) AS artifact_count,
      CAST(SUM(size_bytes) AS BIGINT) AS total_bytes
    FROM active_builds
    GROUP BY bundle_id
    HAVING COUNT(*) > 0
    ORDER BY bundle_id;
  `;

  const bundles = await runQuery(db, reconciliationQuery);

  const gatewayUrl = process.env.GATEWAY_URL || 'http://127.0.0.1:7070';
  const keyMetaRes = await fetch(`${gatewayUrl}/v1/signing-key/current`);
  if (!keyMetaRes.ok) {
    throw new Error(`Failed to fetch signing key metadata: ${keyMetaRes.status}`);
  }
  const keyMeta = await keyMetaRes.json();
  const keyId = keyMeta.key_id;

  const defaultCert = '/app/keys/current/current.cert.pem';
  const defaultKey = '/app/keys/current/current.key.pem';
  const certFile = fs.existsSync(defaultCert) ? defaultCert : path.resolve(process.cwd(), 'keys/current/current.cert.pem');
  const keyFile = fs.existsSync(defaultKey) ? defaultKey : path.resolve(process.cwd(), 'keys/current/current.key.pem');

  for (const bundle of bundles) {
    const bundleId = String(bundle.bundle_id);
    const existing = await runQuery(db, 'SELECT * FROM publications WHERE bundle_id = ?', [bundleId]);

    let receipt;
    if (existing && existing.length > 0) {
      receipt = existing[0];
    } else {
      const requestToken = `token-${bundleId}`;
      const descriptorObj = {
        artifact_count: Number(bundle.artifact_count),
        bundle_id: bundleId,
        total_bytes: Number(bundle.total_bytes)
      };
      const descriptorStr = JSON.stringify(descriptorObj);

      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pub-sig-'));
      const descPath = path.join(tmpDir, 'desc.bin');
      const sigPath = path.join(tmpDir, 'sig.pem');
      fs.writeFileSync(descPath, descriptorStr, 'utf8');

      execFileSync('openssl', [
        'cms', '-sign',
        '-in', descPath,
        '-signer', certFile,
        '-inkey', keyFile,
        '-outform', 'PEM',
        '-binary',
        '-out', sigPath
      ]);

      const signatureStr = fs.readFileSync(sigPath, 'utf8');
      fs.rmSync(tmpDir, { recursive: true, force: true });

      const pubRes = await fetch(`${gatewayUrl}/v1/publications`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          descriptor: descriptorStr,
          signature: signatureStr,
          request_token: requestToken
        })
      });

      const resBody = await pubRes.json();
      if (!pubRes.ok || resBody.error) {
        throw new Error(`Failed to publish bundle ${bundleId}: ${JSON.stringify(resBody)}`);
      }

      await runQuery(db,
        'INSERT INTO publications (bundle_id, request_token, publication_id, key_id, status) VALUES (?, ?, ?, ?, ?)',
        [bundleId, resBody.request_token, resBody.publication_id, keyId, resBody.status]
      );

      receipt = {
        bundle_id: bundleId,
        request_token: resBody.request_token,
        publication_id: resBody.publication_id,
        key_id: keyId,
        status: resBody.status
      };
    }

    console.log(`BUNDLE ${bundleId} SIGNED KEY=${keyId}`);
    console.log(`BUNDLE ${bundleId} PUBLISHED RECEIPT=${receipt.publication_id} TOKEN=${receipt.request_token} STATUS=${receipt.status}`);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
EOF

npm run report
