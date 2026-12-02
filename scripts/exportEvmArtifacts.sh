#!/bin/sh
# Extracts ABI and bytecode from Foundry's out/ artifacts for npm publishing:
#
#   evm/abi/<Contract>.json   The ABI.
#   evm/bin/<Contract>.bin    The creation bytecode, as 0x-prefixed hex. Only for contracts that can be deployed.
#
# This avoids shipping the full out/ directory (~1 GB of ASTs, storage layouts, etc.)
# while still providing ABIs and bytecode for downstream consumers (e.g. typechain, tests).
#
# The files are named by contract alone, so that a consumer can ask for a contract without knowing which source
# file declares it or how Foundry lays out its output.
set -e

OUT_DIR="out"
ABI_DIR="evm/abi"
BIN_DIR="evm/bin"

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required but not installed." >&2
  exit 1
fi

if [ ! -d "$OUT_DIR" ]; then
  echo "Error: $OUT_DIR not found. Run 'forge build' first." >&2
  exit 1
fi

# The files are checked against one another below, so none may be left from an earlier run.
rm -rf "$ABI_DIR" "$BIN_DIR"
mkdir -p "$ABI_DIR" "$BIN_DIR"

exported=0
skipped=0
filtered=0

for sol_dir in "$OUT_DIR"/*.sol; do
  [ -d "$sol_dir" ] || continue
  dir_name=$(basename "$sol_dir")

  # Skip forge test/script artifacts and stdlib.
  case "$dir_name" in
    *.t.sol|*.s.sol) filtered=$(( filtered + 1 )); continue ;;
    Vm.sol|Script.sol|Test.sol|Base.sol|console.sol|console2.sol|\
    StdStyle.sol|StdError.sol|StdAssertions.sol|StdChains.sol|\
    StdCheats.sol|StdInvariant.sol|StdJson.sol|StdMath.sol|\
    StdStorage.sol|StdToml.sol|StdUtils.sol|Std.sol|\
    safeconsole.sol|CommonBase.sol|Components.sol) filtered=$(( filtered + 1 )); continue ;;
  esac

  for json_file in "$sol_dir"/*.json; do
    [ -f "$json_file" ] || continue

    # Extract ABI and bytecode; skip if ABI is empty or absent.
    abi=$(jq -c '.abi // empty | select(length > 0)' "$json_file" 2>/dev/null) || true
    if [ -z "$abi" ]; then
      skipped=$(( skipped + 1 ))
      continue
    fi

    bytecode=$(jq -r '.bytecode.object // empty' "$json_file" 2>/dev/null) || true

    # Bytecode that links a library cannot be deployed without knowing where the library's address goes.
    # No contract links one today; publish that information before one does.
    if ! jq -e '(.bytecode.linkReferences // {}) | length == 0' "$json_file" >/dev/null; then
      echo "Error: $json_file links a library, which the published bytecode does not describe." >&2
      exit 1
    fi

    # Two source files can declare the same interface, which is fine, but two different contracts of one name
    # could not both be published.
    contract=$(basename "$json_file" .json)
    abi_file="$ABI_DIR/$contract.json"
    bin_file="$BIN_DIR/$contract.bin"
    # An interface or an abstract contract has no bytecode ("0x"), and gets no file for it.
    if [ "$bytecode" = "0x" ]; then
      bytecode=""
    fi
    if [ -f "$abi_file" ]; then
      if [ "$(cat "$abi_file")" != "$abi" ] || [ "$(cat "$bin_file" 2>/dev/null || true)" != "$bytecode" ]; then
        echo "Error: two different contracts are named $contract (one is in $dir_name)." >&2
        exit 1
      fi
    fi

    printf '%s' "$abi" > "$abi_file"
    if [ -n "$bytecode" ]; then
      printf '%s' "$bytecode" > "$bin_file"
    fi
    exported=$(( exported + 1 ))
  done
done

if [ "$exported" -eq 0 ]; then
  echo "Error: no EVM artifacts were exported. Check that $OUT_DIR contains valid Foundry artifacts." >&2
  exit 1
fi

echo "Exported $exported EVM ABIs to $ABI_DIR, skipped $skipped, filtered $filtered"
