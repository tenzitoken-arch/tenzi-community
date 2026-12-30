# Third-party notices

The TENZI contracts in this repository import code from the packages below. The packages are not copied into this repository: `npm ci` installs them at the exact versions pinned in `package.json` and `package-lock.json`. The bytecode deployed on BNB Smart Chain Mainnet includes compiled code from the first two packages.

| Package | Version | Used for | License |
|---|---|---|---|
| [@openzeppelin/contracts](https://github.com/OpenZeppelin/openzeppelin-contracts) | 5.4.0 | `ECDSA`, `MessageHashUtils`, `IERC20`, and `ERC1967Proxy` (the source of the two proxies) | MIT |
| [@openzeppelin/contracts-upgradeable](https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable) | 5.4.0 | `Initializable`, `UUPSUpgradeable`, `Ownable2StepUpgradeable`, `PausableUpgradeable`, `ReentrancyGuardUpgradeable`, `EIP712Upgradeable` | MIT |
| [@openzeppelin/upgrades-core](https://github.com/OpenZeppelin/openzeppelin-upgrades) | 1.44.1 | The compiled `ERC1967Proxy` artifact that the bytecode check compares with the two proxies | MIT |
| [hardhat](https://github.com/NomicFoundation/hardhat) | 2.26.3 | Compilation (development tool only) | MIT |
| [ethers](https://github.com/ethers-io/ethers.js) | 6.15.0 | Read-only RPC calls in `scripts/verify-bytecode.js` (development tool only) | MIT |

## OpenZeppelin Contracts and OpenZeppelin Contracts Upgradeable 5.4.0

```
The MIT License (MIT)

Copyright (c) 2016-2025 Zeppelin Group Ltd

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## OpenZeppelin Upgrades

```
The MIT License (MIT)

Copyright (c) 2020-2026 Zeppelin Group Ltd

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

The licenses of the development tools (Hardhat, ethers) are included in their npm packages.
