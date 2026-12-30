# Security policy

## Scope

This policy covers the TENZI Community contracts in this repository and their deployment on BNB Smart Chain Mainnet (Chain ID 56), at the addresses listed in [README.md](README.md#contract-addresses):

- the Matrix proxy, its `TENZI_MatrixCommunity` implementation and the `MatrixContinuity` library;
- the Genesis Registry proxy and its `TENZI_GenesisRegistry` implementation;
- `TENZI_MatrixLens`.

## Reporting a vulnerability

Email **dev@tenzitoken.com** with:

- the affected contract and function;
- a description of the issue and its impact;
- the steps or a proof of concept to reproduce it, preferably against a local fork, never against the live contracts;
- whether you want to be credited.

Please do not open a public GitHub issue, and do not share the details publicly or with third parties.

## Coordinated disclosure

- TENZI will acknowledge your report, review it and keep you informed of the outcome.
- Please give TENZI reasonable time to investigate and, where needed, to act through the owner Safe Multisig before you disclose anything.
- The date and content of any public disclosure are agreed with TENZI in advance.

## Testing rules

- Do not exploit an issue beyond what is needed to show it exists.
- Do not send transactions that harm members, alter their data or degrade the service.
- Do not access other people's data or accounts.

This policy does not establish a bug bounty or any reward.
