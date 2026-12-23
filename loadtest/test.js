import http from "k6/http";
import { check } from "k6";
import { Counter } from "k6/metrics";

const served = new Counter("served_by");

export const options = {
  stages: [
    { duration: "10s", target: 20 },
    { duration: "20s", target: 20 },
    { duration: "5s", target: 0 },
  ],
  thresholds: {
    http_req_failed: ["rate<0.01"],
    http_req_duration: ["p(95)<100"],
    "served_by{node:api1}": ["count>0"],
    "served_by{node:api2}": ["count>0"],
    "served_by{node:api3}": ["count>0"],
  },
};

export default function () {
  const res = http.get("http://172.30.1.6/s/load01", { redirects: 0 });
  check(res, { "ответ 302": (r) => r.status === 302 });
  served.add(1, { node: res.headers["X-Backend"] });
}
