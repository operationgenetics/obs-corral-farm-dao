/**
 * ObsCorral Farm DAO -- Arbitrum One deployment.
 *
 * Usage:  npm install && npm run deploy
 *
 * There is nothing to configure. The contract's constructor takes no arguments;
 * the OBS token address, the master controller wallet and every DAO rule are
 * hardcoded in src/ObsCorralFarmDAO.sol. Scan the QR code with MetaMask mobile
 * (or any WalletConnect wallet), approve, done.
 */
const { ethers } = require("ethers");
const { EthereumProvider } = require("@walletconnect/ethereum-provider");
const QRCode = require("qrcode-terminal");
const fs = require("fs");
const path = require("path");

const ARBITRUM_ONE = 42161;
const URI_FILE = process.env.WC_URI_FILE || "/tmp/wc-uri.txt";
const ARTIFACT = path.join(__dirname, "out", "ObsCorralFarmDAO.sol", "ObsCorralFarmDAO.json");

// Public WalletConnect project id. Override with WC_PROJECT_ID if you have your own.
const WC_PROJECT_ID = process.env.WC_PROJECT_ID || "3a8170812b534d0ff9d794f19a901d64";
const RPC_URL = process.env.ARBITRUM_RPC || "https://arb1.arbitrum.io/rpc";

async function main() {
  if (!fs.existsSync(ARTIFACT)) {
    console.error("Artifact not found. Run `forge build` first.");
    process.exit(1);
  }
  const artifact = JSON.parse(fs.readFileSync(ARTIFACT, "utf8"));
  const bytecode = artifact.bytecode.object;

  if (artifact.abi.some((f) => f.type === "constructor" && f.inputs.length > 0)) {
    console.error("Refusing to deploy: constructor is expected to take zero arguments.");
    process.exit(1);
  }

  const runtimeBytes = (artifact.deployedBytecode?.object?.length ?? 2) / 2 - 1;
  if (runtimeBytes > 24576) {
    console.error(`Refusing to deploy: runtime size ${runtimeBytes} B exceeds the 24576 B EIP-170 limit.`);
    process.exit(1);
  }
  console.log(`Runtime size: ${runtimeBytes} B (limit 24576).`);

  const wc = await EthereumProvider.init({
    projectId: WC_PROJECT_ID,
    chains: [ARBITRUM_ONE],
    rpcMap: { [ARBITRUM_ONE]: RPC_URL },
    metadata: {
      name: "ObsCorral Farm DAO",
      description: "Off-grid coral restoration DAO on Arbitrum One",
      url: "https://obscura.network",
      icons: ["https://avatars.githubusercontent.com/u/37784886"],
    },
    showQrModal: false,
  });

  wc.on("display_uri", (uri) => {
    try {
      fs.writeFileSync(URI_FILE, uri);
    } catch (_) {}
    console.log("\nScan with MetaMask mobile. Make sure the wallet is on Arbitrum One.\n");
    QRCode.generate(uri, { small: true }, (qr) => console.log(qr));
    console.log(`\nWalletConnect URI:\n${uri}\n`);
  });

  await wc.connect();

  const provider = new ethers.BrowserProvider(wc, ARBITRUM_ONE);
  const network = await provider.getNetwork();
  if (Number(network.chainId) !== ARBITRUM_ONE) {
    console.error(`Wrong network: connected to chain ${network.chainId}, expected ${ARBITRUM_ONE} (Arbitrum One).`);
    process.exit(1);
  }

  const signer = await provider.getSigner();
  console.log(`Connected wallet: ${await signer.getAddress()}`);

  const factory = new ethers.ContractFactory(artifact.abi, bytecode, signer);

  // --- cost preflight -------------------------------------------------
  // Arbitrum bundles the L1 calldata posting fee into the gas estimate and
  // refunds any overpayment, so the honest number is estimate x price.
  const deployTx = await factory.getDeployTransaction();
  const estimate = await provider.estimateGas({ ...deployTx, from: await signer.getAddress() });
  const fee = await provider.getFeeData();
  const price = fee.maxFeePerGas ?? fee.gasPrice;
  const gasLimit = (estimate * 125n) / 100n; // 25% headroom; unused gas is refunded

  console.log(`\nGas estimate : ${estimate.toString()}`);
  console.log(`Gas limit    : ${gasLimit.toString()} (25% headroom, unused is refunded)`);
  console.log(`Gas price    : ${ethers.formatUnits(price, "gwei")} gwei`);
  console.log(`Max cost     : ${ethers.formatEther(estimate * price)} ETH\n`);

  console.log("Approve the transaction in MetaMask.");

  const contract = await factory.deploy({ gasLimit });
  console.log(`Broadcast: ${contract.deploymentTransaction().hash}`);
  await contract.waitForDeployment();

  const address = await contract.getAddress();
  console.log(`\nDeployed ObsCorralFarmDAO at ${address}\n`);
  console.log("Next steps, all signed by the master controller wallet");
  console.log("0xaF570ce3b32D765b1236635B0f541a7487A1fB8e:");
  console.log("  1. setupRoomieRobotAndLock(robot, ecdsaPubKey, pqcPubKey)");
  console.log("     Callable right now with placeholder keys, and again with the real");
  console.log("     MCU keys when the Roomie hardware arrives.");
  console.log("  2. setPQCVerifier(verifier)          optional, before sealing only");
  console.log("  3. revokeUpdatesAndSealForever()     IRREVERSIBLE, freezes everything");

  await wc.disconnect();
  process.exit(0);
}

main().catch((e) => {
  console.error("\nDeployment failed:", e);
  process.exit(1);
});
