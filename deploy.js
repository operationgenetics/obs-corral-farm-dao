/**
 * ObsCorral Farm DAO -- Arbitrum One deployment.
 *
 * Usage:  npm install && npm run deploy
 *
 * Zero-argument constructor. Nothing to configure. Scan the QR with MetaMask
 * mobile on Arbitrum One, approve, done.
 *
 * All RPC calls go directly through WalletConnect with an explicit
 * chainId = 42161 on every request, so the wallet cannot silently send
 * the transaction on Ethereum mainnet.
 */
const { EthereumProvider } = require("@walletconnect/ethereum-provider");
const QRCode = require("qrcode-terminal");
const fs = require("fs");
const path = require("path");

const ARBITRUM_ONE = 42161;
const CHAIN_HEX = "0xa4b1";
const URI_FILE = process.env.WC_URI_FILE || "/tmp/wc-uri.txt";
const ARTIFACT = path.join(__dirname, "out", "ObsCorralFarmDAO.sol", "ObsCorralFarmDAO.json");
const WC_PROJECT_ID = process.env.WC_PROJECT_ID || "3a8170812b534d0ff9d794f19a901d64";
const RPC_URL = process.env.ARBITRUM_RPC || "https://arb1.arbitrum.io/rpc";

// Direct JSON-RPC helper (bypasses WalletConnect for reads).
async function rpc(method, params = [], url = RPC_URL) {
  const res = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  const j = await res.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}

async function main() {
  process.on("uncaughtException", (e) => console.error("\n[non-fatal]", e?.message || e));
  process.on("unhandledRejection", (e) => console.error("\n[non-fatal]", e?.message || e));

  if (!fs.existsSync(ARTIFACT)) {
    console.error("Artifact not found. Run `forge build` first.");
    process.exit(1);
  }
  const artifact = JSON.parse(fs.readFileSync(ARTIFACT, "utf8"));
  const bytecode = artifact.bytecode.object;

  if (artifact.abi.some((f) => f.type === "constructor" && f.inputs.length > 0)) {
    console.error("Refusing to deploy: constructor takes zero arguments.");
    process.exit(1);
  }

  // The ABI handed to UIs/APIs must agree with the emitted bytecode: joinDAO must
  // not advertise payable, and the corral events must expose the indexed topics
  // actually logged (LOG3/LOG2). A stale ABI mis-maps the proposal id off-chain.
  function assertAbiShape(abi) {
    const join = abi.find((f) => f.type === "function" && f.name === "joinDAO");
    if (!join || join.stateMutability !== "nonpayable") {
      console.error("Refusing to deploy: joinDAO ABI must be nonpayable (no ETH).");
      process.exit(1);
    }
    const expectedIndexed = { ProposalCreated: 2, Voted: 2, ProposalFinalized: 1 };
    for (const [name, indexed] of Object.entries(expectedIndexed)) {
      const event = abi.find((f) => f.type === "event" && f.name === name);
      const actual = event ? event.inputs.filter((i) => i.indexed).length : -1;
      if (actual !== indexed) {
        console.error(
          `Refusing to deploy: ${name} ABI has ${actual} indexed inputs, bytecode emits ${indexed}.`
        );
        process.exit(1);
      }
    }
  }
  assertAbiShape(artifact.abi);
  const runtimeBytes = (artifact.deployedBytecode?.object?.length ?? 2) / 2 - 1;
  if (runtimeBytes > 24576) {
    console.error(`Refusing to deploy: runtime size ${runtimeBytes} B exceeds 24576 B EIP-170 limit.`);
    process.exit(1);
  }
  console.log(`Runtime size: ${runtimeBytes} B (limit 24576).`);

  // --- WalletConnect session: Arbitrum One ONLY ---
  const wc = await EthereumProvider.init({
    projectId: WC_PROJECT_ID,
    chains: [ARBITRUM_ONE],
    optionalChains: [],
    rpcMap: { [ARBITRUM_ONE]: RPC_URL },
    metadata: {
      name: "ObsCorral DAO — ARBITRUM ONE (gas: ETH)",
      description: "Deploy on Arbitrum One (chain 42161). Gas is paid in Arbitrum's native ETH.",
      url: "https://obscura.network",
      icons: ["https://avatars.githubusercontent.com/u/37784886"],
    },
    showQrModal: false,
  });

  wc.on("display_uri", (uri) => {
    try { fs.writeFileSync(URI_FILE, uri); } catch (_) {}
    console.log("\n>>> FIRST: In MetaMask, tap the network name at the top and switch to ARBITRUM ONE.\n");
    console.log(">>> THEN scan this QR code:\n");
    QRCode.generate(uri, { small: true }, (qr) => console.log(qr));
    console.log(`\nWalletConnect URI:\n${uri}\n`);
  });

  await wc.connect();
  console.log("WalletConnect connected.");

  // Cleanly tear down the WC session on any abort so stale sessions don't
  // pile up in MetaMask and start answering cross-wired (root cause of the
  // transient "4663" garbage chainId responses).
  async function die(msg) {
    console.error(msg);
    try { await wc.disconnect(); } catch (_) {}
    process.exit(1);
  }

  // --- Request accounts ---
  const accounts = await wc.request({ method: "eth_requestAccounts" });
  const from = accounts[0];
  const fromAddr = from.startsWith("0x") ? from : "0x" + from;
  console.log(`Wallet: ${fromAddr}`);

  // --- Chain verification: robust parsing + ground-truth block probe + VOTING ---
  // Evidence from live sessions: eth_chainId sometimes returns DECIMAL strings
  // ("42161" parsed as hex = 270689) and occasionally transient junk ("4663"),
  // even when the wallet is genuinely on Arbitrum. So we sample multiple times
  // and take a majority: any Arbitrum confirmation + zero mainnet = go.
  function parseChainId(raw) {
    if (raw == null) return -1;
    const s = String(raw).trim();
    try { return Number(BigInt(s)); }           // BigInt auto-detects 0x vs decimal
    catch (_) { return -1; }
  }

  async function getChainRaw() {
    try { return await wc.request({ method: "eth_chainId" }); }
    catch (_) { return null; }
  }

  const MAINNET_RPC = "https://ethereum-rpc.publicnode.com";

  // Ground truth: compare the wallet's own latest block height against direct
  // Arbitrum and Ethereum mainnet RPCs. Heights differ by orders of magnitude,
  // so this is unambiguous and bypasses any chainId serialization weirdness.
  async function probeActiveChain() {
    let wBlock = null;
    try { wBlock = BigInt(await wc.request({ method: "eth_blockNumber" })); }
    catch (_) { wBlock = null; }
    let aBlock = null, mBlock = null;
    try { aBlock = BigInt(await rpc("eth_blockNumber")); } catch (_) {}
    try { mBlock = BigInt(await rpc("eth_blockNumber", [], MAINNET_RPC)); } catch (_) {}
    const dist = (a, b) => (a == null || b == null) ? null : (a > b ? a - b : b - a);
    const dA = dist(wBlock, aBlock), dM = dist(wBlock, mBlock);
    let verdict = "unknown";
    if (dA != null && dA <= 40n) verdict = "arbitrum";
    else if (dM != null && dM <= 10n) verdict = "mainnet";
    return { wBlock, aBlock, mBlock, dA, dM, verdict };
  }

  const CHAIN_NAMES = { 1: "Ethereum Mainnet", 42161: "Arbitrum One", 4663: "Robinhood Chain" };

  // STRICT check: net_version AND the live block-height probe must BOTH say
  // Arbitrum. A single 42161 from a stale/session answer is NOT enough — we
  // proved the wallet can be on Robinhood Chain (4663) while one sample still
  // replies 42161 from a cached session. Never send a tx on a maybe-Arbitrum.
  async function strictSample() {
    const raw = await getChainRaw();
    let netVer = null;
    try { netVer = await wc.request({ method: "net_version" }); } catch (_) {}
    const netId = parseChainId(netVer);
    const parsed = parseChainId(raw);
    const probe = await probeActiveChain();
    const arb = netId === ARBITRUM_ONE && probe.verdict === "arbitrum";
    const label = CHAIN_NAMES[netId] || (netId > 0 ? `chain ${netId}` : "unknown chain");
    console.log(`  net_version=${netVer} (${label}) | chainId=${parsed} | probe=${probe.verdict} => ${arb ? "ARBITRUM CONFIRMED" : "NOT Arbitrum"}`);
    return { arb, netId, parsed, probe, label };
  }

  // Poll until TWO consecutive strict samples confirm Arbitrum One.
  async function waitForArbitrum(timeoutMs) {
    const deadline = Date.now() + timeoutMs;
    let streak = 0;
    while (Date.now() < deadline) {
      const s = await strictSample();
      streak = s.arb ? streak + 1 : 0;
      if (streak >= 2) return true;
      await new Promise(r => setTimeout(r, 2000));
    }
    return false;
  }

  async function requestSwitch() {
    try {
      await wc.request({ method: "wallet_switchEthereumChain", params: [{ chainId: CHAIN_HEX }] });
      return true;
    } catch (e) {
      console.log(`  switch request result: ${e?.message || e}`);
      return false;
    }
  }

  async function requestAdd() {
    try {
      await wc.request({
        method: "wallet_addEthereumChain",
        params: [{
          chainId: CHAIN_HEX, chainName: "Arbitrum One",
          nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
          rpcUrls: [RPC_URL], blockExplorerUrls: ["https://arbiscan.io"],
        }],
      });
      return true;
    } catch (e) {
      console.log(`  add-chain result: ${e?.message || e}`);
      return false;
    }
  }

  console.log("\nChecking MetaMask network...");
  // If the phone is ALREADY on Arbitrum One, do NOT fire add/switch requests —
  // those prompts can dislodge the wallet. Only escalate if the quick check fails.
  let confirmed = await waitForArbitrum(6000);
  if (!confirmed) {
    console.log(">>> APPROVE any 'Add network' / 'Switch network' prompt on your phone. <<<");
    await requestAdd();
    await requestSwitch();
    confirmed = await waitForArbitrum(25000);
  }
  for (let attempt = 1; attempt <= 3 && !confirmed; attempt++) {
    console.log(`\nStill not on Arbitrum One. Manual switch needed (${attempt}/3).`);
    console.log(">>> META_MASK MOBILE: tap the network name at the TOP -> select 'Arbitrum One'. <<<");
    console.log(">>> If Arbitrum One is missing: add custom network RPC https://arb1.arbitrum.io/rpc , chain ID 42161, symbol ETH. <<<");
    await requestSwitch();
    confirmed = await waitForArbitrum(25000);
  }

  if (!confirmed) {
    await die(`\nFAILED: MetaMask is NOT on Arbitrum One — no transaction was sent.

  Your wallet kept reporting chain 4663 = Robinhood Chain (or another
  non-Arbitrum chain). To fix on your PHONE:
  1. MetaMask -> tap the network name at the top
  2. Select 'Arbitrum One' (add it as a custom network if absent:
     RPC https://arb1.arbitrum.io/rpc, chain ID 42161, symbol ETH)
  3. Settings -> WalletConnect -> disconnect stale 'ObsCorral Farm DAO' sessions
  4. Ask for a NEW QR and scan it again.`);
  }
  console.log("CONFIRMED: MetaMask is on Arbitrum One (net_version=42161 + live Arb blocks).");
  console.log("  NETWORK PROOF: wallet chain = 42161; tx will pin chainId 0xa4b1.");
  console.log("  FEE CURRENCY: ETH is Arbitrum One's NATIVE gas token (docs.arbitrum.io).");
  console.log("  => 'ETH' on the fee line is CORRECT. Check the NETWORK NAME, not the symbol.");

  // Re-confirm strictly right before signing. A drift back to 4663/mainnet aborts.
  console.log("\nPre-sign re-verification...");
  if (!(await waitForArbitrum(12000))) {
    await die("Wallet drifted off Arbitrum One before signing. Nothing was sent.");
  }
  console.log("Proceeding to deploy tx.");

  // --- Estimate gas via direct Arbitrum RPC ---
  console.log("\nEstimating gas...");
  const deployData = "0x" + bytecode.replace(/^0x/, "");

  let estimate, gasLimit, gasPrice;
  try {
    const estimateHex = await rpc("eth_estimateGas", [{ from: fromAddr, data: deployData }]);
    estimate = BigInt(estimateHex);
    gasLimit = (estimate * 125n) / 100n;
    const feeHex = await rpc("eth_gasPrice");
    gasPrice = BigInt(feeHex);
  } catch (e) {
    console.log(`Gas estimation failed (${e.message}), using defaults...`);
    estimate = 5_000_000n;
    gasLimit = 6_000_000n;
    gasPrice = 100_000_000n; // 0.1 gwei
  }

  // --- Arbitrum One native ETH gas (EIP-1559) ---
  // Fetch the fee fields from the ARBITRUM RPC so MetaMask prices the tx in
  // Arbitrum's native ETH and labels the network "Arbitrum One", not mainnet.
  let maxPriorityFeePerGas;
  try { maxPriorityFeePerGas = BigInt(await rpc("eth_maxPriorityFeePerGas")); }
  catch (_) { maxPriorityFeePerGas = (gasPrice * 10n) / 100n; }
  const maxFeePerGas = gasPrice * 2n > maxPriorityFeePerGas * 2n
    ? gasPrice * 2n : maxPriorityFeePerGas * 2n;
  const maxCost = gasLimit * maxFeePerGas;

  console.log(`Gas estimate : ${estimate}`);
  console.log(`Gas limit    : ${gasLimit} (25% headroom, unused refunded)`);
  console.log(`Base fee     : ${Number(gasPrice) / 1e9} gwei (Arbitrum One)`);
  console.log(`Max fee      : ${Number(maxFeePerGas) / 1e9} gwei | priority ${Number(maxPriorityFeePerGas) / 1e9} gwei`);
  console.log(`Max cost     : ${Number(maxCost) / 1e18} ETH (Arbitrum One native ETH)\n`);

  // --- Pre-flight: can the wallet actually pay? (direct Arbitrum RPC) ---
  // Includes a 10% buffer for the Arbitrum L1 data-fee component.
  const balance = BigInt(await rpc("eth_getBalance", [fromAddr, "latest"]));
  const required = (gasLimit * maxFeePerGas * 11n) / 10n;
  console.log(`Balance      : ${Number(balance) / 1e18} ETH (Arbitrum One)`);
  console.log(`Required     : ~${Number(required) / 1e18} ETH (incl. 10% L1-fee buffer)`);
  if (balance < required) {
    await die(`INSUFFICIENT FUNDS on Arbitrum One — aborting before wasting a signature.

  Wallet  : ${fromAddr}
  Balance : ${Number(balance) / 1e18} ETH
  Needed  : ~${Number(required) / 1e18} ETH (MetaMask will add its own gas buffer on top)

  ACTION: send at least 0.001 ETH to the address above, WITHDRAWN/BRIDGED
  ON THE ARBITRUM ONE NETWORK (not Ethereum), then ask for a new QR.
  Current Arbitrum gas is ~${Number(gasPrice) / 1e9} gwei so 0.001 ETH gives
  comfortable margin for this ~${estimate}-gas contract deploy.`);
  }
  console.log("");

  // --- Send deploy tx directly through WalletConnect with explicit chainId ---
  console.log("Sending deploy transaction to MetaMask (chain 42161)...");
  // CRITICAL: do NOT re-issue wallet_addEthereumChain / wallet_switchEthereumChain
  // here. On MetaMask mobile those fire fresh prompts that temporarily knock
  // the wallet off Arbitrum (observed live: chain stayed 42161 but the block
  // probe went stale, causing a false abort with no tx prompt ever shown).
  // The chain was strictly confirmed above — send the tx immediately.
  console.log("Approve in MetaMask. It must show NETWORK: Arbitrum One and FEE: ETH.\n");

  const txHash = await wc.request({
    method: "eth_sendTransaction",
    params: [{
      from: fromAddr,
      data: deployData,
      gas: "0x" + gasLimit.toString(16),
      type: "0x2",
      maxFeePerGas: "0x" + maxFeePerGas.toString(16),
      maxPriorityFeePerGas: "0x" + maxPriorityFeePerGas.toString(16),
      chainId: CHAIN_HEX,
    }],
  });
  console.log(`Tx hash: ${txHash}`);
  console.log(`Track: https://arbiscan.io/tx/${txHash}`);

  // --- Wait for receipt via direct Arbitrum RPC ---
  console.log("Waiting for confirmation...");
  let receipt = null;
  for (let i = 0; i < 60; i++) {
    await new Promise(r => setTimeout(r, 3000));
    receipt = await rpc("eth_getTransactionReceipt", [txHash]);
    if (receipt) break;
  }

  if (!receipt || receipt.status !== "0x1") {
    await die("Transaction failed or timed out.");
  }

  const address = receipt.contractAddress;
  console.log(`\n*** Deployed ObsCorralFarmDAO at ${address} ***`);
  console.log(`https://arbiscan.io/address/${address}\n`);

  console.log("Next steps (master wallet 0xaF57...fB8e):");
  console.log("  1. setupRoomieRobotAndLock(robot, ecdsaPubKey, pqcPubKey)");
  console.log("     Callable now with placeholder keys; re-call with real MCU keys later.");
  console.log("  2. (optional) setPQCVerifier(verifier)  pre-seal only; Pqcwots already wired");
  console.log("  3. revokeUpdatesAndSealForever()       IRREVERSIBLE");

  await wc.disconnect();
  process.exit(0);
}

main().catch(async (e) => {
  console.error("\nDeployment failed:", e);
  // Best-effort session teardown so retries start from a clean slate.
  try { if (typeof wc !== "undefined" && wc) await wc.disconnect(); } catch (_) {}
  process.exit(1);
});
