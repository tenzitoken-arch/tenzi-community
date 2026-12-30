# TENZI Community

The on-chain membership network of TENZI, with invitations, a 5-level matrix and numbered Genesis membership, built on **BNB Smart Chain (BSC)** and compatible with other EVM networks.  

This repository contains the exact Solidity source code of the TENZI Community contracts deployed on BNB Smart Chain Mainnet, the compiler configuration that reproduces them, and a script that compares the build with the code running on-chain.

## Technology Stack

- **Blockchain**: BNB Smart Chain + EVM-compatible chains  
- **Smart Contracts**: Solidity ^0.8.24 (compiled with 0.8.24+commit.e11b9ed9)  
- **Frontend**: React + ethers.js (the TENZI Community app at [app.tenzitoken.com](https://app.tenzitoken.com/); not part of this repository)  
- **Development**: Hardhat 2.26.3, OpenZeppelin Contracts and Contracts Upgradeable 5.4.0  

## Supported Networks

**Deployed:** TENZI Community is deployed only on:

- **BNB Smart Chain Mainnet** (Chain ID: 56)  

**Technically compatible:** the contracts use no BNB Chain-specific feature. They could be compiled and deployed on other EVM-compatible networks that support the `paris` EVM version. TENZI has no official deployment on any other network: only the addresses in this README are official.

## Contract Addresses

| Network | Core Contract | Token Contract | (Optional: Vault / Router / Governance) |
|---|---|---|---|
| BNB Mainnet | Matrix proxy [`0x8eF7003bd9EaB5Eee85c85A2F331Fe16Ee724F95`](https://bscscan.com/address/0x8eF7003bd9EaB5Eee85c85A2F331Fe16Ee724F95) | None: TENZI Community has no token | Owner: Safe Multisig [`0x464f9CAe15583144910104D45Eb26653409a3BBa`](https://bscscan.com/address/0x464f9CAe15583144910104D45Eb26653409a3BBa) |

The six contracts were deployed on 25/12/2026. All six are verified on BscScan.

| Contract | Source | Address |
|---|---|---|
| Matrix proxy (ERC1967Proxy) | OpenZeppelin `ERC1967Proxy` | [`0x8eF7003bd9EaB5Eee85c85A2F331Fe16Ee724F95`](https://bscscan.com/address/0x8eF7003bd9EaB5Eee85c85A2F331Fe16Ee724F95#code) |
| Matrix implementation | [`contracts/matrix/TENZI_MatrixCommunity.sol`](contracts/matrix/TENZI_MatrixCommunity.sol) | [`0x45F9A54C26e88705793bff6ee0903Ad2830477dB`](https://bscscan.com/address/0x45F9A54C26e88705793bff6ee0903Ad2830477dB#code) |
| MatrixContinuity library | [`contracts/matrix/MatrixContinuity.sol`](contracts/matrix/MatrixContinuity.sol) | [`0x5b1B29eD38982E7bcaa5Ffb45465D8047bA4AFC3`](https://bscscan.com/address/0x5b1B29eD38982E7bcaa5Ffb45465D8047bA4AFC3#code) |
| Matrix Lens (read-only) | [`contracts/TENZI_MatrixLens.sol`](contracts/TENZI_MatrixLens.sol) | [`0x08BD5A6afAa69a4b835f0A26939092EE16bf7a19`](https://bscscan.com/address/0x08BD5A6afAa69a4b835f0A26939092EE16bf7a19#code) |
| Genesis Registry proxy (ERC1967Proxy) | OpenZeppelin `ERC1967Proxy` | [`0xf9cFe8f772a2d25107FAf66340b97F5aE076B43f`](https://bscscan.com/address/0xf9cFe8f772a2d25107FAf66340b97F5aE076B43f#code) |
| Genesis Registry implementation | [`contracts/genesis/TENZI_GenesisRegistry.sol`](contracts/genesis/TENZI_GenesisRegistry.sol) | [`0x2BC99abC40B0c90481e22632cD69247DFF7fa7b4`](https://bscscan.com/address/0x2BC99abC40B0c90481e22632cD69247DFF7fa7b4#code) |

Users interact with the two proxies. Deployment transactions and blocks are listed in [`deployments/bsc-mainnet.json`](deployments/bsc-mainnet.json).

## Features

- **Invitation-based membership network:** every member has one sponsor and a position in the network. Each member has up to 10 positions in their first level: 3 direct slots for personal invitations and 7 slots filled automatically. Each member's matrix has 5 levels.  
- **Continuity of placement:** a library (`MatrixContinuity`) keeps automatic placement moving with a bounded gas budget per link, independent of the size of the network. If placement is ever delayed, anyone can call `advanceContinuity` to move it forward.  
- **Numbered Genesis membership:** the Genesis Registry records Genesis numbers from 1 to 5,000, one per wallet, for members who already hold a position in the Matrix. Numbers are granted through EIP-712 attestations, within a configured limit of 250 per hour, or by the owner with a public reason. At most 500 numbers can be granted by the owner.  
- **Read-only Lens:** `TENZI_MatrixLens` composes the Matrix's public data for apps. It has no owner, no state and no write functions.  
- **Governance by Safe Multisig:** both proxies are owned by a 2-of-3 Safe Multisig. Upgrades (UUPS), pausing and the other owner functions need two authorized signatures. Ownership moves in two steps.  
- **No economic functionality in Community:** no token, rewards, balances, claims, custody or transfers of funds. Members pay only the network gas of their own transactions.  

## Repository contents

```
contracts/
  matrix/TENZI_MatrixCommunity.sol   Matrix implementation (UUPS)
  matrix/MatrixCore.sol              shared Matrix logic
  matrix/MatrixStorage.sol           storage layout of the Matrix proxy
  matrix/MatrixContinuity.sol        external library (linked)
  genesis/TENZI_GenesisRegistry.sol  Genesis Registry implementation (UUPS)
  TENZI_MatrixLens.sol               read-only Lens
deployments/bsc-mainnet.json         addresses, deployment transactions and blocks
scripts/verify-bytecode.js           on-chain bytecode comparison
hardhat.config.js                    compiler settings used for the deployment
```

The Solidity files are byte-for-byte the files that were compiled for the deployment (source commit `d791472`), including their CRLF line endings. Changing a single byte changes the metadata hash at the end of the bytecode, so [`.gitattributes`](.gitattributes) keeps them out of any line-ending conversion. Third-party code comes from npm at the exact versions in `package-lock.json`: OpenZeppelin Contracts 5.4.0, OpenZeppelin Contracts Upgradeable 5.4.0, and the `ERC1967Proxy` artifact of `@openzeppelin/upgrades-core` 1.44.1.

## Build

Requirements: Node.js 20 or later and npm.

```bash
git clone https://github.com/tenzitoken-arch/tenzi-community.git
cd tenzi-community
npm ci
npx hardhat compile
```

Compiler settings are in [`hardhat.config.js`](hardhat.config.js): solc 0.8.24, optimizer enabled with 200 runs, EVM version `paris`, no via-IR. They are the same settings that BscScan shows for the verified contracts.

## Verify the deployed bytecode

```bash
npm run verify:bytecode
# or with another BNB Smart Chain Mainnet RPC endpoint:
BSC_RPC_URL=https://your-bsc-rpc node scripts/verify-bytecode.js
```

The script makes read-only RPC calls (`eth_chainId`, `eth_getCode`, `eth_getStorageAt`). It needs no account, key or API key, and it sends no transaction. For each of the six contracts it:

1. compares the runtime code returned by `eth_getCode` with the compiled `deployedBytecode`, byte for byte, including the Solidity metadata hash;
2. checks the immutables, which are the only bytes written at deployment, against their expected values:
   - `MatrixContinuity`: its own address (library call protection);
   - `TENZI_MatrixCommunity` and `TENZI_GenesisRegistry`: their own address (UUPS `__self`);
   - `TENZI_MatrixLens`: the Matrix proxy address;
3. links `TENZI_MatrixCommunity` to the deployed `MatrixContinuity` address before comparing it.

The two proxies are compared with the OpenZeppelin `ERC1967Proxy` artifact that `@openzeppelin/hardhat-upgrades` deploys. The script also reads each proxy's EIP-1967 implementation slot, which must point to the implementation verified above.

Expected output ends with:

```
All six runtime bytecodes match this repository, and both proxies point to the verified implementations.
```

The script exits with code 0 when everything matches and 1 when anything differs. If an owner-approved upgrade ever replaces an implementation, the slot check will report it. In that case this repository will be updated with the new sources.

## Technical review

The public technical review v2.0 covers these contracts and their deployment on BNB Smart Chain Mainnet. It is available in English and Spanish, online and as PDF, at [tenzitoken.com/audit](https://tenzitoken.com/audit/).

It is an internal technical review by TENZI, not an independent external audit.

## Official channels

- Website: [tenzitoken.com](https://tenzitoken.com/)
- App: [app.tenzitoken.com](https://app.tenzitoken.com/)
- Official contracts: [tenzitoken.com/crypto](https://tenzitoken.com/crypto#official-contracts)
- X: [x.com/TenziToken](https://x.com/TenziToken)
- Telegram bot: [t.me/tenzitokenbot](https://t.me/tenzitokenbot)

Only the addresses listed here and on [tenzitoken.com/crypto](https://tenzitoken.com/crypto#official-contracts) are official.

## Security

To report a vulnerability, email **dev@tenzitoken.com** and follow [SECURITY.md](SECURITY.md). Do not open a public issue or publish details before coordinating with TENZI.

## License

The TENZI source code in this repository is released under the [MIT License](LICENSE), as declared in the SPDX header of each Solidity file. Third-party components and their licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Trademarks

The MIT License covers the source code in this repository only. It grants no right to use the TENZI name or brand, its logos, Aria, or any other proprietary graphic material of the TENZI ecosystem.
