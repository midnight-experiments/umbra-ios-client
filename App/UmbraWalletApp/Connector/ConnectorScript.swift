// The script the dApp modal injects at document start, in the main frame only (spec 00099, Part 4): it puts the
// wallet under its own key of `window.midnight`, with the DApp Connector API 4.1.0's objects as the web wallet's shim
// gives them (`src/connector/shim.ts`, `umbra-web-client`): a connected API whose methods are calls to the app, proving
// providers whose `check` and `prove` are calls too, and errors of the API's type (`{type, code, reason, message}`).
// Calls reach the app through the message handler `umbraConnector`, captured here before the page's own scripts run,
// and each carries the document's token, received from the app at the hello. Byte arrays cross as
// `{"$bytes": base64}`, big integers as `{"$bigint": decimal}`, `undefined` as `{"$undefined": true}`.
//
// The app asks the page's key material provider for a circuit's pieces through `__umbraConnectorAsk`, which answers only
// with this document's token. A page restored from the back-forward cache says hello again: the connections made before
// fail `Disconnected`.

import UmbraWallet

enum ConnectorScript {
    /// The name of the message handler the script calls.
    static let handler = "umbraConnector"
    /// The function the app calls to ask the page's key material provider.
    static let ask = "__umbraConnectorAsk"

    /// The wallet's icon as a data URL, so the page loads nothing to show it.
    static let icon = "data:image/svg+xml," + (##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="14" fill="#0000FE"/><circle cx="32" cy="32" r="17" fill="none" stroke="#FFFFFF" stroke-width="4"/><rect x="29" y="22" width="6" height="6" fill="#FFFFFF"/><rect x="29" y="30" width="6" height="6" fill="#FFFFFF"/><rect x="29" y="38" width="6" height="6" fill="#FFFFFF"/></svg>"##
        .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")

    static var source: String {
        let methods = ConnectorAPI.connectedMethods.map { "\"\($0)\"" }.joined(separator: ",")
        return body
            .replacingOccurrences(of: "%HANDLER%", with: handler)
            .replacingOccurrences(of: "%ASK%", with: ask)
            .replacingOccurrences(of: "%KEY%", with: ConnectorAPI.key)
            .replacingOccurrences(of: "%RDNS%", with: ConnectorAPI.rdns)
            .replacingOccurrences(of: "%NAME%", with: ConnectorAPI.name)
            .replacingOccurrences(of: "%VERSION%", with: ConnectorAPI.version)
            .replacingOccurrences(of: "%ICON%", with: icon)
            .replacingOccurrences(of: "%METHODS%", with: methods)
    }

    private static let body = #"""
    (() => {
      "use strict";
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers["%HANDLER%"];
      if (!handler || window.top !== window) return;
      const post = handler.postMessage.bind(handler);
      const CODES = ["InternalError", "Rejected", "InvalidRequest", "PermissionRejected", "Disconnected", "InsufficientFunds"];
      const MATERIAL_CALLS = ["getZKIR", "getProverKey", "getVerifierKey"];
      const METHODS = [%METHODS%];
      const apiError = (code, reason) => {
        const why = typeof reason === "string" ? reason : String(reason);
        return Object.assign(new Error(why), { type: "DAppConnectorAPIError", code: CODES.includes(code) ? code : "InternalError", reason: why });
      };
      const toBase64 = (bytes) => {
        let text = "";
        for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
        return btoa(text);
      };
      const fromBase64 = (text) => {
        const s = atob(text);
        const out = new Uint8Array(s.length);
        for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
        return out;
      };
      const encode = (value) => {
        if (value === undefined || typeof value === "function") return { $undefined: true };
        if (typeof value === "bigint") return { $bigint: value.toString() };
        if (value instanceof Uint8Array) return { $bytes: toBase64(value) };
        if (Array.isArray(value)) return value.map(encode);
        if (typeof value === "object" && value !== null && Object.getPrototypeOf(value) === Object.prototype) {
          const out = {};
          for (const [key, item] of Object.entries(value)) out[key] = encode(item);
          return out;
        }
        return value;
      };
      const decode = (value) => {
        if (Array.isArray(value)) return value.map(decode);
        if (typeof value === "object" && value !== null) {
          const keys = Object.keys(value);
          if (keys.length === 1 && typeof value.$bytes === "string") return fromBase64(value.$bytes);
          if (keys.length === 1 && typeof value.$bigint === "string") return BigInt(value.$bigint);
          if (keys.length === 1 && "$undefined" in value) return undefined;
          const out = {};
          for (const [key, item] of Object.entries(value)) out[key] = decode(item);
          return out;
        }
        return value;
      };
      const answered = (reply) => {
        if (typeof reply !== "object" || reply === null) throw apiError("InternalError", "the wallet gave no answer");
        if (reply.ok === true) return decode(reply.value);
        const error = reply.error || {};
        throw apiError(error.code, error.reason === undefined ? "the wallet gave no reason" : error.reason);
      };
      const gone = () => apiError("Disconnected", "the wallet's page closed or moved while the call waited: connect again");

      // Each hello starts a generation; a connection belongs to the one it was made in.
      let token;
      let hello;
      let generation = 0;
      const keyMaterials = new Map();
      let nextHandle = 1;
      const sayHello = () => {
        token = undefined;
        hello = post({ hello: true }).then(
          (reply) => { token = answered(reply); },
          () => { throw gone(); },
        );
        hello.catch(() => undefined);
      };
      sayHello();
      window.addEventListener("pageshow", (event) => {
        if (!event.persisted) return;
        generation += 1;
        keyMaterials.clear();
        sayHello();
      });

      const call = async (method, args, owner) => {
        await hello;
        if (owner !== undefined && owner !== generation) throw apiError("Disconnected", "the page was shown again since this connection was made: connect again");
        let reply;
        try {
          reply = await post({ token, method, args: encode(args) });
        } catch (error) {
          throw gone();
        }
        return answered(reply);
      };

      Object.defineProperty(window, "%ASK%", {
        enumerable: false,
        configurable: false,
        writable: false,
        value: async (asked, handle, piece, location, max) => {
          if (asked !== token) return { ok: false, reason: "the page that asked is gone" };
          const provider = keyMaterials.get(handle);
          if (provider === undefined || !MATERIAL_CALLS.includes(piece) || typeof location !== "string") {
            return { ok: false, reason: `no key material provider ${String(handle)} for ${String(piece)}(${String(location)})` };
          }
          try {
            const bytes = await provider[piece](location);
            if (!(bytes instanceof Uint8Array)) return { ok: false, reason: `the key material provider's ${piece}(${location}) gave no bytes` };
            // Over the room the wallet has for it: its size alone crosses.
            if (typeof max !== "number" || bytes.byteLength > max) return { ok: false, size: bytes.byteLength };
            return { ok: true, bytes: toBase64(bytes) };
          } catch (error) {
            const reason = error && typeof error.reason === "string" ? error.reason : error && typeof error.message === "string" ? error.message : String(error);
            return { ok: false, reason };
          }
        },
      });

      const provingProvider = (handle, owner) =>
        Object.freeze({
          check: async (preimage, location) => call("check", [handle, preimage, location], owner),
          prove: async (preimage, location, overwriteBindingInput) => call("prove", [handle, preimage, location, overwriteBindingInput], owner),
        });

      const connection = (owner) => {
        const api = {};
        for (const method of METHODS) api[method] = (...args) => call(method, args, owner);
        api.getConnectionStatus = async () => (owner === generation ? call("getConnectionStatus", [], owner) : { status: "disconnected" });
        api.getProvingProvider = async (provider) => {
          if (MATERIAL_CALLS.some((piece) => typeof (provider && provider[piece]) !== "function")) {
            throw apiError("InvalidRequest", `a key material provider needs the functions ${MATERIAL_CALLS.join(", ")}`);
          }
          const keyMaterial = `kmp-${nextHandle++}`;
          keyMaterials.set(keyMaterial, provider);
          try {
            const answer = await call("getProvingProvider", [{ keyMaterial }], owner);
            if (typeof (answer && answer.provingProvider) !== "string") throw apiError("InternalError", "the wallet answered getProvingProvider without a handle");
            return provingProvider(answer.provingProvider, owner);
          } catch (error) {
            keyMaterials.delete(keyMaterial);
            throw error;
          }
        };
        return Object.freeze(api);
      };

      const wallet = Object.freeze({
        rdns: "%RDNS%",
        name: "%NAME%",
        icon: "%ICON%",
        apiVersion: "%VERSION%",
        connect: async (networkId) => {
          await hello;
          const owner = generation;
          await call("connect", [networkId], owner);
          return connection(owner);
        },
      });
      if (typeof window.midnight !== "object" || window.midnight === null) window.midnight = {};
      Object.defineProperty(window.midnight, "%KEY%", { value: wallet, enumerable: true, configurable: false, writable: false });
    })();
    """#
}
