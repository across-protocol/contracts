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
# file declares it or how Foundry lays out its output. Only contracts declared under contracts/ are published, and
# the few of a dependency that EXTRA_SOURCES names.
set -e

OUT_DIR="out"
SRC_DIR="contracts"
# Contracts of a dependency that are published as well, each named by the source file that declares it, so that
# which version of the dependency it comes from is stated here and not left to Foundry's layout.
#   ERC1967Proxy: the proxy that script/utils/DeploymentUtils.sol deploys each SpokePool behind.
EXTRA_SOURCES="node_modules/@openzeppelin/contracts-v4/proxy/ERC1967/ERC1967Proxy.sol"
ARTIFACT_DIR="evm"
ABI_DIR="$ARTIFACT_DIR/abi"
BIN_DIR="$ARTIFACT_DIR/bin"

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
deployable=0
skipped=0
filtered=0
extra_found=""

# Foundry nests an artifact (out/<dir>/X.sol/) when two source files share a file name, so walk the whole tree.
for json_file in $(find "$OUT_DIR" -path '*.sol/*.json' | sort); do
  # Extract the ABI; skip if it is empty or absent.
  abi=$(jq -c '.abi // empty | select(length > 0)' "$json_file" 2>/dev/null) || true
  if [ -z "$abi" ]; then
    skipped=$(( skipped + 1 ))
    continue
  fi

  # Publish only what this package declares, and the few contracts named in EXTRA_SOURCES. Tests, scripts and
  # dependencies (OpenZeppelin, forge-std) are otherwise left out: a dependency's contracts are for that dependency
  # to publish, and two versions of one can share a name.
  source=$(jq -r '(.metadata.settings.compilationTarget // {}) | keys[0] // empty' "$json_file")
  if [ -z "$source" ]; then
    echo "Error: $json_file does not say which source file it was compiled from." >&2
    exit 1
  fi
  case "$source" in
    "$SRC_DIR"/*) ;;
    *)
      case " $EXTRA_SOURCES " in
        *" $source "*) extra_found="$extra_found $source" ;;
        *) filtered=$(( filtered + 1 )); continue ;;
      esac
      ;;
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
  abi_file="$ABI_DIR/$contract.json"
  bin_file="$BIN_DIR/$contract.bin"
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
done

if [ "$exported" -eq 0 ]; then
  echo "Error: no EVM artifacts were exported. Check that $OUT_DIR contains valid Foundry artifacts." >&2
  exit 1
fi

# A source named above that was not compiled would otherwise go missing from the package without a word.
for source in $EXTRA_SOURCES; do
  case " $extra_found " in
    *" $source "*) ;;
    *)
      echo "Error: $source is named in EXTRA_SOURCES, but $OUT_DIR has no artifact compiled from it." >&2
      exit 1
      ;;
  esac
done

echo "Exported $exported ABIs and $deployable bytecode files to $ARTIFACT_DIR, skipped $skipped, filtered $filtered"
