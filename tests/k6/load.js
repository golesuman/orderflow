import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';

// Target arrival-rate test: POST /orders with a fresh Idempotency-Key.
// SLO: p95 < 250ms at RATE req/s. Pass BASE_URL and optional RATE, e.g.:
//   RATE=200 k6 run -e BASE_URL=https://... tests/k6/load.js
// This consumes stock. Re-run tests/seed-items.sh after a long test.
const RATE = Number(__ENV.RATE || 100);

export const options = {
  scenarios: {
    orders: {
      executor: 'ramping-arrival-rate',
      startRate: 10,
      timeUnit: '1s',
      preAllocatedVUs: 50,
      maxVUs: 300,
      stages: [
        { duration: '1m', target: Math.max(10, Math.floor(RATE / 2)) },
        { duration: '3m', target: RATE },
        { duration: '1m', target: 0 },
      ],
    },
  },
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
}

export function handleSummary(data) {
  return { stdout: `rate=${RATE}/s p95=${data.metrics.http_req_duration.values['p(95)'].toFixed(1)}ms fail=${(data.metrics.http_req_failed.values.rate * 100).toFixed(2)}%\n` };
}
