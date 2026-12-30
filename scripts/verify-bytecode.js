#!/usr/bin/env node
// Compares the runtime bytecode of the six deployed contracts with this repository's build.
//
//   npx hardhat compile
//   node scripts/verify-bytecode.js            # reads BNB Smart Chain Mainnet (read-only RPC calls)
//   BSC_RPC_URL=https://... node scripts/verify-bytecode.js
//
// Only eth_chainId, eth_getCode and eth_getStorageAt are called. No account, key or transaction is used.
//
// Method: the code returned by eth_getCode is compared byte for byte with the compiled
// deployedBytecode, including the Solidity metadata hash. The only bytes that differ by design are
// immutables, written at deployment; they are compared separately with their expected values:
//   - MatrixContinuity: the library's own address (call protection, PUSH20 at byte 1);
//   - TENZI_MatrixCommunity and TENZI_GenesisRegistry: the UUPS __self immutable (their own address);
//   - TENZI_MatrixLens: the Matrix proxy address.
// TENZI_MatrixCommunity is linked to the deployed MatrixContinuity library before the comparison.
// The two proxies are compared with the ERC1967Proxy artifact shipped in @openzeppelin/upgrades-core,
// which @openzeppelin/hardhat-upgrades deploys.
'use strict'
const fs = require('fs')
const path = require('path')
const { ethers } = require('ethers')

const ROOT = path.resolve(__dirname, '..')
const RPC = process.env.BSC_RPC_URL || 'https://bsc-dataseed.bnbchain.org'
const dep = JSON.parse(fs.readFileSync(path.join(ROOT, 'deployments', 'bsc-mainnet.json'), 'utf8'))
const C = dep.contracts

function readLocal(source, name) {
  const dir = path.join(ROOT, 'artifacts', source)
  const file = path.join(dir, name + '.json')
  if (!fs.existsSync(file)) throw new Error('Missing build output for ' + name + '. Run: npx hardhat compile')
  const dbg = JSON.parse(fs.readFileSync(path.join(dir, name + '.dbg.json'), 'utf8'))
  const bi = JSON.parse(fs.readFileSync(path.resolve(dir, dbg.buildInfo), 'utf8'))
  const c = bi.output.contracts[source][name]
  const s = bi.input.settings
  return {
    object: c.evm.deployedBytecode.object,
    linkReferences: c.evm.deployedBytecode.linkReferences || {},
    ranges: Object.values(c.evm.deployedBytecode.immutableReferences || {}).flat(),
    isLibrary: c.evm.deployedBytecode.object.startsWith('73' + '0'.repeat(40)),
    compiler: { solc: bi.solcLongVersion, optimizer: s.optimizer, evmVersion: s.evmVersion },
  }
}

function link(object, linkReferences, libraries) {
  let code = object
  for (const [file, libs] of Object.entries(linkReferences)) {
    for (const [lib, refs] of Object.entries(libs)) {
      const addr = libraries[lib]
      if (!addr) throw new Error('No address for library ' + file + ':' + lib)
      for (const { start, length } of refs) {
        code = code.slice(0, start * 2) + addr.slice(2).toLowerCase() + code.slice((start + length) * 2)
      }
    }
  }
  return code
}

function mask(hex, ranges) {
  const b = Buffer.from(hex.replace(/^0x/, ''), 'hex')
  const values = ranges.map(({ start, length }) => {
    if (start + length > b.length) return 'out-of-range'
    const v = '0x' + b.subarray(start, start + length).toString('hex')
    b.fill(0, start, start + length)
    return v
  })
  return { masked: b.toString('hex'), values }
}

const word = (a) => ethers.zeroPadValue(a, 32).toLowerCase()

function expectedLocal(source, name, immutableValue, libraries) {
  const l = readLocal(source, name)
  const ranges = [...l.ranges]
  if (l.isLibrary) ranges.push({ start: 1, length: 20 })
  return { code: link(l.object, l.linkReferences, libraries || {}), ranges, immutableValue, compiler: l.compiler, source: source + ':' + name }
}

function expectedProxy() {
  const p = require.resolve('@openzeppelin/upgrades-core/artifacts/@openzeppelin/contracts-v5/proxy/ERC1967/ERC1967Proxy.sol/ERC1967Proxy.json')
  const a = JSON.parse(fs.readFileSync(p, 'utf8'))
  return { code: a.deployedBytecode.replace(/^0x/, ''), ranges: [], immutableValue: null, compiler: { source: '@openzeppelin/upgrades-core (OpenZeppelin Contracts v5 ERC1967Proxy)' }, source: '@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol:ERC1967Proxy' }
}

async function main() {
  const provider = new ethers.JsonRpcProvider(RPC, undefined, { staticNetwork: true })
  const net = await provider.send('eth_chainId', [])
  if (Number(net) !== 56) throw new Error('RPC is not BNB Smart Chain Mainnet (chainId ' + Number(net) + ')')

  const libraries = { MatrixContinuity: C.continuityLibrary.address }
  const items = [
    ['MatrixContinuity (library)', C.continuityLibrary.address, expectedLocal('contracts/matrix/MatrixContinuity.sol', 'MatrixContinuity', C.continuityLibrary.address.toLowerCase())],
    ['TENZI_MatrixCommunity (implementation)', C.matrixImplementation.address, expectedLocal('contracts/matrix/TENZI_MatrixCommunity.sol', 'TENZI_MatrixCommunity', word(C.matrixImplementation.address), libraries)],
    ['Matrix proxy (ERC1967Proxy)', C.matrixProxy.address, expectedProxy()],
    ['TENZI_MatrixLens', C.lens.address, expectedLocal('contracts/TENZI_MatrixLens.sol', 'TENZI_MatrixLens', word(C.matrixProxy.address))],
    ['TENZI_GenesisRegistry (implementation)', C.registryImplementation.address, expectedLocal('contracts/genesis/TENZI_GenesisRegistry.sol', 'TENZI_GenesisRegistry', word(C.registryImplementation.address))],
    ['Genesis Registry proxy (ERC1967Proxy)', C.registryProxy.address, expectedProxy()],
  ]

  let allOk = true
  for (const [label, address, exp] of items) {
    const onchain = (await provider.getCode(address)).toLowerCase()
    const got = mask(onchain, exp.ranges)
    const want = mask(exp.code.toLowerCase(), exp.ranges)
    const codeMatch = onchain !== '0x' && got.masked === want.masked
    const immutablesOk = got.values.every((v) => v === exp.immutableValue)
    const ok = codeMatch && immutablesOk
    allOk = allOk && ok
    console.log((ok ? 'MATCH   ' : 'MISMATCH') + '  ' + label)
    console.log('          address          ' + address)
    console.log('          source           ' + exp.source)
    console.log('          runtime bytes    ' + (onchain.length - 2) / 2)
    console.log('          on-chain keccak  ' + ethers.keccak256(onchain))
    console.log('          immutables       ' + exp.ranges.length + ' range(s), ' + (immutablesOk ? 'expected values' : 'UNEXPECTED values'))
  }
  // EIP-1967 implementation slot of each proxy: it must point to the implementation checked above.
  const IMPL_SLOT = '0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc'
  for (const [label, proxy, impl] of [
    ['Matrix proxy', C.matrixProxy.address, C.matrixImplementation.address],
    ['Genesis Registry proxy', C.registryProxy.address, C.registryImplementation.address],
  ]) {
    const slot = await provider.getStorage(proxy, IMPL_SLOT)
    const ok = slot.toLowerCase() === word(impl)
    allOk = allOk && ok
    console.log((ok ? 'MATCH   ' : 'MISMATCH') + '  ' + label + ' implementation slot -> ' + ethers.getAddress('0x' + slot.slice(-40)))
  }

  console.log(allOk ? '\nAll six runtime bytecodes match this repository, and both proxies point to the verified implementations.' : '\nAt least one contract does not match.')
  process.exit(allOk ? 0 : 1)
}

main().catch((e) => { console.error(e.message); process.exit(2) })
