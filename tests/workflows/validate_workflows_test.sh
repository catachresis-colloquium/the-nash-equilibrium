#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# Test: GitHub Workflows Validation
# Verifies that all workflows follow the standards
# Run without arguments from the repo root to also check the standards callers
# and their lockfile. An explicit directory runs the generic template checks.

set -euo pipefail

WORKFLOWS_DIR="${1:-.github/workflows}"
ERRORS=0
WARNINGS=0

# ANSI colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_error() {
    echo -e "${RED}ERROR${NC}: $*" >&2
    ERRORS=$((ERRORS + 1))
}

log_warning() {
    echo -e "${YELLOW}WARN${NC}: $*" >&2
    WARNINGS=$((WARNINGS + 1))
}

log_pass() {
    echo -e "${GREEN}PASS${NC}: $*" >&2
}

log_info() {
    echo -e "${BLUE}INFO${NC}: $*" >&2
}

# Verify workflows directory exists
if [ ! -d "$WORKFLOWS_DIR" ]; then
    log_error "Workflows directory not found: $WORKFLOWS_DIR"
    exit 1
fi

echo ""
log_info "Validating workflows in: $WORKFLOWS_DIR"
echo ""

#==============================================================================
# TEST 1: CHECK EACH WORKFLOW FILE
#==============================================================================

WORKFLOW_COUNT=0
while IFS= read -r workflow_file; do
    [ -z "$workflow_file" ] && continue
    WORKFLOW_COUNT=$((WORKFLOW_COUNT + 1))
done < <(find "$WORKFLOWS_DIR" \( -name "*.yml" -o -name "*.yaml" \) 2>/dev/null | sort)

echo "Found $WORKFLOW_COUNT workflow file(s)"
echo ""

while IFS= read -r workflow_file; do
    [ -z "$workflow_file" ] && continue

    WORKFLOW_NAME=$(basename "$workflow_file")

    # TEST 1a: SPDX Header
    if head -10 "$workflow_file" 2>/dev/null | grep -q "SPDX-License-Identifier"; then
        log_pass "  $WORKFLOW_NAME: SPDX header present"
    else
        log_warning "  $WORKFLOW_NAME: No SPDX header"
    fi

    # TEST 1b: Has 'name' field
    if grep -q "^name:" "$workflow_file" 2>/dev/null; then
        log_pass "  $WORKFLOW_NAME: Has 'name' field"
    else
        log_error "  $WORKFLOW_NAME: Missing 'name' field"
    fi

done < <(find "$WORKFLOWS_DIR" \( -name "*.yml" -o -name "*.yaml" \) 2>/dev/null | sort)

#==============================================================================
# TEST 2: REQUIRED WORKFLOWS
#==============================================================================

echo ""
log_info "Checking for required workflows"
echo ""

REQUIRED_WORKFLOWS=(
    "hypatia-scan.yml"
    "codeql.yml"
    "scorecard.yml"
    "quality.yml"
    "mirror.yml"
    "instant-sync.yml"
    "guix-nix-policy.yml"
    "rsr-antipattern.yml"
    "security-policy.yml"
    "wellknown-enforcement.yml"
    "workflow-linter.yml"
    "npm-bun-blocker.yml"
    "ts-blocker.yml"
    "scorecard-enforcer.yml"
    "secret-scanner.yml"
)

FOUND_COUNT=0
for required in "${REQUIRED_WORKFLOWS[@]}"; do
    if [ -f "$WORKFLOWS_DIR/$required" ]; then
        log_pass "Found: $required"
        FOUND_COUNT=$((FOUND_COUNT + 1))
    else
        log_warning "Missing: $required"
        WARNINGS=$((WARNINGS + 1))
    fi
done

echo ""
echo "Found $FOUND_COUNT/${#REQUIRED_WORKFLOWS[@]} required workflows"
echo ""

# The repository uses Bun for CI workflow checks. Parse the YAML so comments,
# quoting, and step-level uses cannot be mistaken for a reusable workflow call.
if [ "$#" -eq 0 ]; then
    log_info "Checking reusable workflow pins and lockfile"
    if ! bun run - "$WORKFLOWS_DIR" <<'JS'
const dir = process.argv[2];
const readYaml = async (name) => Bun.YAML.parse(await Bun.file(`${dir}/${name}`).text());
const lock = await readYaml("actions.lock");
const callers = [
    ["governance", "governance", "hyperpolymath"],
    ["hypatia-scan", "hypatia", "hyperpolymath"],
    ["mirror", "mirror", "hyperpolymath"],
    ["rust-ci", "rust-ci", "hyperpolymath"],
    ["scorecard", "scorecard", "hyperpolymath"],
    ["secret-scanner", "scan", "metadatastician"],
];
let sharedPin;
function fail(workflow, message) {
    console.error(`${workflow}: ${message}`);
    process.exitCode = 1;
}

function checkNestedDependencies(file, key, visited) {
    if (visited.has(key)) return;
    visited.add(key);
    for (const child of lock.dependencies?.[key]?.uses ?? []) {
        if (!Object.hasOwn(lock.dependencies, child)) {
            fail(file, `actions.lock dependency ${key} references missing dependency ${child}`);
        } else {
            checkNestedDependencies(file, child, visited);
        }
    }
}

for (const [name, job, owner] of callers) {
    const file = `${name}.yml`;
    const workflow = await readYaml(file);
    const repo = `${owner}/standards`;
    const target = `${repo}/.github/workflows/${name}-reusable.yml`;
    const ref = workflow.jobs?.[job]?.uses;
    const [path, pin, extra] = typeof ref === "string" ? ref.split("@") : [];
    if (path !== target || !/^[a-f0-9]{40}$/.test(pin ?? "") || extra !== undefined) {
        fail(file, `expected jobs.${job}.uses to call ${target} at a full commit SHA; got ${ref}`);
        continue;
    }

    // The five hyperpolymath callers advance together. The scanner uses a
    // different upstream, so its lock entry is checked against its own pin.
    if (owner === "hyperpolymath") {
        sharedPin ??= pin;
        if (pin !== sharedPin) fail(file, `expected shared standards revision ${sharedPin}; got ${pin}`);
    }

    const key = `${repo}@${pin}`;
    const refs = lock.workflows?.[`.github/workflows/${file}`];
    if (!Array.isArray(refs) || refs.length !== 1 || refs[0] !== key) {
        fail(file, `expected actions.lock to list only ${key}; got ${JSON.stringify(refs)}`);
    }
    const commit = lock.dependencies?.[key]?.commit;
    if (commit !== `sha1-${pin}`) {
        fail(file, `expected actions.lock dependency ${key} to resolve to sha1-${pin}; got ${commit}`);
    }
    checkNestedDependencies(file, key, new Set());
}
JS
    then
        log_error "Reusable workflow pin or lockfile validation failed"
    else
        log_pass "Reusable workflow pins and lockfile entries agree"
    fi
fi

#==============================================================================
# SUMMARY
#==============================================================================

echo "═══════════════════════════════════════════════════════════════════════════════"
echo "WORKFLOW VALIDATION SUMMARY"
echo "═══════════════════════════════════════════════════════════════════════════════"
echo ""
echo -e "Errors:   ${RED}${ERRORS}${NC}"
echo -e "Warnings: ${YELLOW}${WARNINGS}${NC}"
echo ""

if [ "$ERRORS" -eq 0 ]; then
    echo -e "${GREEN}✓ Workflow validation PASSED${NC}"
    [ "$WARNINGS" -gt 0 ] && echo -e "  (with $WARNINGS recommendations)"
    exit 0
else
    echo -e "${RED}✗ Workflow validation FAILED${NC}"
    echo "  Please fix the errors above."
    exit 1
fi
