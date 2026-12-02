#!/usr/bin/env node
// The relay a phone reaches the Mac's UmbraDB server through: it listens on one address and port and forwards every
// HTTP request, and every WebSocket upgrade (the topics' socket of the following), to one target, the server's API.
// The admin port (10541) is never a target. It listens on 127.0.0.1 unless another address is given: a phone needs the
// Mac's local address, which exposes the API to the local network for as long as the relay runs, so that address is
// given only for a phone's run and the relay is stopped when the run ends. Node 18 or later, no dependency.
//
//   node scripts/lan-relay.mjs --port 10900 [--listen 127.0.0.1] [--target http://127.0.0.1:10540] [--log FILE]
//
// Requests are forwarded as they come, bodies streamed both ways and unchanged; only the Host header names the target.
// With --log, each request is a line of FILE when it ends: { seq, method, path, status, bytesUp, bytesDown, ms }, the
// bytes of the bodies; a WebSocket is one line when it closes, its bytes those of the frames both ways after the
// upgrade (`method` `WS`). It prints what it listens on and where it forwards to, and stops on Ctrl-C or SIGTERM.

import { appendFileSync, writeFileSync } from "node:fs";
import { createServer, request as httpRequest } from "node:http";
import { connect } from "node:net";
import { networkInterfaces } from "node:os";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: {
    port: { type: "string" },
    listen: { type: "string", default: "127.0.0.1" },
    target: { type: "string", default: "http://127.0.0.1:10540" },
    log: { type: "string" },
  },
});
const fail = (message) => {
  process.stderr.write(`lan-relay: ${message}\n`);
  process.exit(2);
};
const port = Number(values.port);
if (!Number.isInteger(port) || port <= 10000 || port > 65535) fail("--port is a port above 10000");
let target;
try {
  target = new URL(values.target);
} catch {
  fail("--target is a URL such as http://127.0.0.1:10540");
}
if (target.protocol !== "http:") fail("--target is an http:// address");
const targetPort = Number(target.port || 80);
// The admin port answers the server's own administration: it is never relayed.
if (targetPort === 10541) fail("the admin port 10541 is never relayed; the target is the API port");
if (target.pathname !== "/" || target.search !== "") fail("--target is the server's base address, with no path");
const listen = values.listen;
if (values.log !== undefined) writeFileSync(values.log, "");

let seq = 0;
const record = (entry) => {
  if (values.log !== undefined) appendFileSync(values.log, `${JSON.stringify(entry)}\n`);
};
/** The request's headers for the target: its own, with the Host the target's. */
const headersFor = (req) => ({ ...req.headers, host: target.host });

const server = createServer((req, res) => {
  const n = ++seq;
  const started = performance.now();
  let bytesUp = 0;
  let bytesDown = 0;
  let status = 0;
  let done = false;
  const end = (note) => {
    if (done) return;
    done = true;
    record({ seq: n, method: req.method, path: req.url, status, bytesUp, bytesDown, ms: Math.round(performance.now() - started), ...(note ? { note } : {}) });
  };
  const upstream = httpRequest(
    { host: target.hostname, port: targetPort, method: req.method, path: req.url, headers: headersFor(req) },
    (answer) => {
      status = answer.statusCode ?? 0;
      res.writeHead(status, answer.rawHeaders);
      answer.on("data", (chunk) => {
        bytesDown += chunk.length;
      });
      answer.pipe(res);
      answer.on("end", () => end());
      answer.on("error", () => {
        end("the target's answer broke off");
        res.destroy();
      });
    },
  );
  upstream.on("error", (error) => {
    end(`the target could not be reached: ${error.message}`);
    if (!res.headersSent) {
      res.writeHead(502, { "content-type": "application/json" });
      res.end(JSON.stringify({ error: { code: "relay", message: "the relay could not reach the server" } }));
    } else {
      res.destroy();
    }
  });
  req.on("data", (chunk) => {
    bytesUp += chunk.length;
  });
  req.pipe(upstream);
  res.on("close", () => {
    if (!done) {
      end("the client closed the connection");
      upstream.destroy();
    }
  });
});

/** The upgraded connections, closed at the stop. */
const upgraded = new Set();

// A WebSocket upgrade: the request as it came, Host aside, then the two connections joined until either closes.
server.on("upgrade", (req, socket, head) => {
  const n = ++seq;
  upgraded.add(socket);
  const started = performance.now();
  let bytesUp = head.length;
  let bytesDown = 0;
  let closed = false;
  const upstream = connect(targetPort, target.hostname, () => {
    const lines = [`${req.method} ${req.url} HTTP/1.1`];
    for (const [name, value] of Object.entries(headersFor(req))) {
      for (const v of Array.isArray(value) ? value : [value]) lines.push(`${name}: ${v}`);
    }
    upstream.write(`${lines.join("\r\n")}\r\n\r\n`);
    if (head.length > 0) upstream.write(head);
    socket.pipe(upstream);
    upstream.pipe(socket);
  });
  socket.on("data", (chunk) => {
    bytesUp += chunk.length;
  });
  upstream.on("data", (chunk) => {
    bytesDown += chunk.length;
  });
  const close = (note) => {
    if (closed) return;
    closed = true;
    record({ seq: n, method: "WS", path: req.url, status: 101, bytesUp, bytesDown, ms: Math.round(performance.now() - started), note });
    upgraded.delete(socket);
    socket.destroy();
    upstream.destroy();
  };
  socket.on("close", () => close("closed by the client"));
  upstream.on("close", () => close("closed by the server"));
  socket.on("error", () => close("the client's connection failed"));
  upstream.on("error", () => close("the server's connection failed"));
});

server.on("error", (error) => fail(`cannot listen on ${listen}:${port}: ${error.message}`));
server.listen(port, listen, () => {
  const loopback = listen === "127.0.0.1" || listen === "::1" || listen === "localhost";
  const addresses =
    listen === "0.0.0.0" || listen === "::"
      ? Object.values(networkInterfaces()).flat().filter((a) => a && a.family === "IPv4").map((a) => a.address)
      : [listen];
  process.stdout.write(`lan-relay: listening on ${listen}:${port}, forwarding to ${target.origin}\n`);
  process.stdout.write(`lan-relay: the app's server address: ${addresses.map((a) => `http://${a}:${port}`).join(" or ")}\n`);
  if (!loopback) process.stdout.write("lan-relay: reachable from the local network until it is stopped\n");
});

const stop = () => {
  for (const socket of upgraded) socket.destroy();
  server.close(() => process.exit(0));
  server.closeAllConnections?.();
  setTimeout(() => process.exit(0), 2000).unref();
};
process.on("SIGTERM", stop);
process.on("SIGINT", stop);
