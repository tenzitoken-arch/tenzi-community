// Compiler settings used for the BNB Smart Chain Mainnet deployment of 25/12/2026.
// They must not be changed: the bytecode check in scripts/verify-bytecode.js depends on them.
/** @type import('hardhat/config').HardhatUserConfig */
module.exports = {
  solidity: {
    compilers: [
      {
        version: "0.8.24",
        settings: {
          optimizer: { enabled: true, runs: 200 },
          evmVersion: "paris"
        }
      }
    ]
  },
  networks: {
    // BNB Smart Chain Mainnet. Read-only: this repository holds no accounts or keys.
    bsc: {
      url: process.env.BSC_RPC_URL || "https://bsc-dataseed.bnbchain.org",
      chainId: 56,
      accounts: []
    }
  }
};
