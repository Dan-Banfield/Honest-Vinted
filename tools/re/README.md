# Reverse-engineering helpers

These are small Python 3 scripts for reading the decrypted `Vinted` Mach-O. They need only the standard library, so they run in the Linux container, which has no Apple toolchain. `llvm-objdump` is also available there for disassembly.

All of them assume an arm64 thin binary in which `__TEXT` starts at file offset 0. That means VM address = file offset + `0x100000000` for `__TEXT`.

Run them as `python3 -I tools/re/<script>.py ...`. The binary is untrusted input, so `-I` keeps Python from importing anything from the current directory.

| Script | Usage | What it prints |
|---|---|---|
| `fields.py` | `fields.py BIN REGEX` | Swift `__swift5_fieldmd` records: model name, then `field : mangled type` for every type whose mangled name matches REGEX. Use it to learn API JSON shapes (e.g. `SvcPricingPublicApi`, `ItemBoxPriceDisplay`). |
| `hasfields.py` | `hasfields.py BIN field1,field2 tools/re/fields.py` | Types that have *all* of the listed fields. |
| `xref.py` | `xref.py BIN selectorName` | The selref, the `__objc_stubs` stub, and every call site (`adrp+ldr` of the selref, or `bl` to the stub) for an ObjC selector. |
| `bl.py` | `bl.py BIN 0xADDR` | Every `b`/`bl` to ADDR, plus `adrp+add` that materialises ADDR (function pointers, closures, string literals). |
| `stub.py` | `stub.py BIN 0xSTUB...` | Which imported symbol each `__stubs` address calls (via the indirect symbol table). |
| `stubaddr.py` | `stubaddr.py BIN _symbol` | The reverse lookup: the `__stubs` address for an imported symbol (e.g. `_SecItemCopyMatching`). Feed the result to `bl.py`. |
| `smallstr.py` | `smallstr.py BIN word...` | Hit counts for Swift small strings (15 bytes or fewer). These are built from MOVZ/MOVK immediates and never appear in `__cstring`. Set `SS_VERBOSE=-v` to print the addresses. |
| `strb.py` | `strb.py BIN 0xPAGE 0xOFF` | `strb`/`ldrb` of a global byte at PAGE+OFF via `adrp`. Use it to find who sets or reads a Bool global, such as the Liquid Glass flag. **`__text` bounds are hard-coded for build 30267.** |
| `ptr.py` | `ptr.py BIN 0xADDR` | File offsets of chained-fixup rebase pointers that point at ADDR. |
| `crypt.py` | `crypt.py DIR` | The `cryptid` of every Mach-O under DIR. 0 means decrypted. |

## Facts that save time

- **Swift string literals longer than 15 bytes** are referenced as `(literal_addr - 0x20) | 0x8000000000000000`. The `adrp+add` pair yields `literal_addr - 0x20`, so search with `bl.py BIN <literal_addr - 0x20>`.
- `__DATA` for build 30267 starts at `0x1055a0000`.
- Swift globals initialised with `swift_once` have an initialiser function. Find writers of the global with `strb.py`, or with `bl.py` on its address.
- Entitlements are embedded as an XML plist in the main binary. Use `strings -a Vinted | grep -A40 '<key>keychain-access-groups'`.

## Getting the binary

```sh
gh api -H 'Accept: application/octet-stream' \
  repos/dan-banfield/honest-vinted/releases/assets/857372758 > vinted.ipa
mkdir ipa && cd ipa && unzip -q ../vinted.ipa        # Payload/Vinted.app/Vinted
strings -a Payload/Vinted.app/Vinted > ../strings.txt
```

Put the IPA in its own empty directory, outside the repo, such as the session scratchpad.
