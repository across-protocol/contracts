#!/bin/sh
# Extracts ABI and bytecode from Foundry's out/ artifacts for npm publishing:
#
#   evm/abi/<Contract>.json   The ABI.
#   evm/bin/<Contract>.bin    The creation bytecode, as 0x-prefixed hex. Only for contracts that can be deployed.
#
# Contracts declared under contracts/test/ are for tests alone, and are kept apart from the rest, so that none is
# taken for a contract that is deployed in production:
#
#   evm/test/abi/<Contract>.json
#   evm/test/bin/<Contract>.bin
#
# This avoids shipping the full out/ directory (~1 GB of ASTs, storage layouts, etc.)
# while still providing ABIs and bytecode for downstream consumers (e.g. typechain, tests).
#
# The files are named by contract alone, so that a consumer can ask for a contract without knowing which source
# file declares it or how Foundry lays out its output. Only contracts declared under contracts/ are published.
set -e

OUT_DIR="out"
SRC_DIR="contracts"
TEST_SRC_DIR="$SRC_DIR/test"
ARTIFACT_DIR="evm"
TEST_ARTIFACT_DIR="$ARTIFACT_DIR/test"

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required but not installed." >&2
  exit 1
fi

if [ ! -d "$OUT_DIR" ]; then
  echo "Error: $OUT_DIR not found. Run 'forge build' first." >&2
  exit 1
fi

# The files are checked against one another below, so none may be left from an earlier run.
rm -rf "$ARTIFACT_DIR/abi" "$ARTIFACT_DIR/bin" "$TEST_ARTIFACT_DIR"
mkdir -p "$ARTIFACT_DIR/abi" "$ARTIFACT_DIR/bin" "$TEST_ARTIFACT_DIR/abi" "$TEST_ARTIFACT_DIR/bin"

exported=0
deployable=0
for_tests=0
skipped=0
filtered=0

# Foundry nests an artifact (out/<dir>/X.sol/) when two source files share a file name, so walk the whole tree.
for json_file in $(find "$OUT_DIR" -path '*.sol/*.json' | sort); do
  # Extract the ABI; skip if it is empty or absent.
  abi=$(jq -c '.abi // empty | select(length > 0)' "$json_file" 2>/dev/null) || true
  if [ -z "$abi" ]; then
    skipped=$(( skipped + 1 ))
    continue
  fi

  # Publish only what this package declares. Tests, scripts and dependencies (OpenZeppelin, forge-std) are left
  # out: a dependency's contracts are for that dependency to publish, and two versions of one can share a name.
  source=$(jq -r '(.metadata.settings.compilationTarget // {}) | keys[0] // empty' "$json_file")
  if [ -z "$source" ]; then
    echo "Error: $json_file does not say which source file it was compiled from." >&2
    exit 1
  fi
  case "$source" in
    "$SRC_DIR"/*) ;;
    *) filtered=$(( filtered + 1 )); continue ;;
  esac

  bytecode=$(jq -r '.bytecode.object // empty' "$json_file" 2>/dev/null) || true

  # Bytecode that links a library cannot be deployed without knowing where the library's address goes.
  # No contract links one today; publish that information before one does.
  if ! jq -e '(.bytecode.linkReferences // {}) | length == 0' "$json_file" >/dev/null; then
    echo "Error: $json_file links a library, which the published bytecode does not describe." >&2
    exit 1
  fi

  # Two source files can declare the same interface, which is fine, but two different contracts of one name
  # could not both be published.
  # The name comes from the artifact and not its file name, which Foundry suffixes with the compiler's version
  # (X.0.8.30.json) when a source file is compiled by more than one.
  contract=$(jq -r '.metadata.settings.compilationTarget[]' "$json_file")
  case "$source" in
    "$TEST_SRC_DIR"/*) dir="$TEST_ARTIFACT_DIR"; other_dir="$ARTIFACT_DIR" ;;
    *) dir="$ARTIFACT_DIR"; other_dir="$TEST_ARTIFACT_DIR" ;;
  esac
  abi_file="$dir/abi/$contract.json"
  bin_file="$dir/bin/$contract.bin"
  # A name is published once, so that a consumer who looks in both places finds one contract.
  if [ -f "$other_dir/abi/$contract.json" ]; then
    echo "Error: $contract names both a test contract and one that is not (one is declared in $source)." >&2
    exit 1
  fi
  # An interface or an abstract contract has no bytecode ("0x"), and gets no file for it.
  if [ "$bytecode" = "0x" ]; then
    bytecode=""
  fi
  if [ -f "$abi_file" ]; then
    if [ "$(cat "$abi_file")" != "$abi" ] || [ "$(cat "$bin_file" 2>/dev/null || true)" != "$bytecode" ]; then
      echo "Error: two different contracts are named $contract (one is declared in $source)." >&2
      exit 1
    fi
  fi

  printf '%s' "$abi" > "$abi_file"
  if [ -n "$bytecode" ]; then
    printf '%s' "$bytecode" > "$bin_file"
    deployable=$(( deployable + 1 ))
  fi
  exported=$(( exported + 1 ))
  if [ "$dir" = "$TEST_ARTIFACT_DIR" ]; then
    for_tests=$(( for_tests + 1 ))
  fi
done

if [ "$exported" -eq 0 ]; then
  echo "Error: no EVM artifacts were exported. Check that $OUT_DIR contains valid Foundry artifacts." >&2
  exit 1
fi

echo "Exported $exported ABIs and $deployable bytecode files to $ARTIFACT_DIR ($for_tests of the ABIs to $TEST_ARTIFACT_DIR), skipped $skipped, filtered $filtered"
