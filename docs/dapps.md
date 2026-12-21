# dApps

A dApp's page opened in the app: how it reaches the wallet, what is approved, the limits, and what ends a session.

Config's last section, dApps, lists the dApp addresses added there: an `https` address, or plain `http` for an address
of this device or the local network. A tap opens one in a modal over the app: the page in a `WKWebView` over the whole
screen, and a bar at the bottom with its address and Close. The page finds the wallet in `window.midnight` under the
wallet's own key, as the DApp Connector API 4.1.0 describes it, with the web wallet's methods, refusals and approvals
([its table](https://github.com/midnight-experiments/umbra-web-client/blob/main/docs/connector.md)):

- `connect` and each transaction ask for the user's approval, in a sheet over the page, one at a time, naming the
  page's origin; a refusal answers `Rejected`;
- `makeTransfer` and `balanceUnsealedTransaction` hand a transaction back unsubmitted, one at a time, and not while
  the Send sheet sends a transfer;
- a dApp's circuits are checked and proved on the device from the page's own key material, never with the wallet's
  own circuits' material, with at most 64 MiB of a page's material held at once and 4 of its circuits at a time;
- `getUnshieldedBalances`, `getTxHistory`, `signData`, `balanceSealedTransaction` and `makeIntent` are refused as not
  implemented.

A call from a frame, from another origin, from an earlier document or after the session ended is refused. A
navigation of the main frame ends the page's calls, approvals and connection; closing the modal, a logout, another
wallet or another network ends the session.
