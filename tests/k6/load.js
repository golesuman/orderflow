import http from 'k6/http';
import { check, sleep } from 'k6';
import exec from 'k6/execution';

// Legit traffic: POST /orders with fresh Idempotency-Key per iteration.
// SLO: p95 < 250ms @ 100 VUs. Pass BASE_URL, e.g.:
//   k6 run -e BASE_URL=https://xxxx.execute-api.ap-south-1.amazonaws.com tests/k6/load.js
export const options = {
  stages: [
    { duration: '1m', target: 50 },
    { duration: '3m', target: 100 },
    { duration: '1m', target: 0 },
  ],
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<250'],
  },
};

const BASE_URL = __ENV.BASE_URL;

export default function () {
  const key = `load-${exec.vu.idInTest}-${exec.iterationInInstance}-${Date.now()}`;
  const res = http.post(
    `${BASE_URL}/orders`,
    JSON.stringify({ customer_id: `cust-${exec.vu.idInTest}`, items: [{ sku: 'SKU-1', qty: 1 }] }),
    { headers: { 'Content-Type': 'application/json', 'Idempotency-Key': key } },
  );
  check(res, {
    'created': (r) => r.status === 201,
    'has order_id': (r) => (r.json() || {}).order_id !== undefined,
  });
  sleep(0.5);
}

export function handleSummary(data) {
  return { stdout: `p95=${data.metrics.http_req_duration.values['p(95)'].toFixed(1)}ms fail=${(data.metrics.http_req_failed.values.rate * 100).toFixed(2)}%\n` };
}
