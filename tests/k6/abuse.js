import http from 'k6/http';
import { check, sleep } from 'k6';

// Abuse traffic: burst from few keys WITHOUT idempotency discipline +
// oversized bodies. Expect WAF 403s / API 4xx, and legit traffic unaffected.
// Run alongside load.js against the edge (CloudFront) domain:
//   k6 run -e BASE_URL=https://xxxx.cloudfront.net tests/k6/abuse.js
export const options = {
  stages: [{ duration: '2m', target: 60 }],
  thresholds: {
    // most abuse should be rejected at edge/app — not 5xx
    http_req_failed: ['rate<0.95'],
  },
};

const BASE_URL = __ENV.BASE_URL;

export default function () {
  // 1. missing idempotency key -> 422
  let r1 = http.post(
    `${BASE_URL}/orders`,
    JSON.stringify({ customer_id: 'evil', items: [{ sku: 'X', qty: 9999 }] }),
    { headers: { 'Content-Type': 'application/json' } },
  );
  check(r1, { 'rejected (4xx/403)': (r) => r.status === 422 || r.status === 403 || r.status === 429 });

  // 2. oversized body -> rejected
  let big = 'A'.repeat(200 * 1024);
  let r2 = http.post(`${BASE_URL}/orders`, JSON.stringify({ blob: big }), {
    headers: { 'Content-Type': 'application/json', 'Idempotency-Key': 'abuse' },
  });
  check(r2, { 'oversized rejected': (r) => r.status >= 400 });
  sleep(0.2);
}
