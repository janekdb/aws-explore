#!/usr/bin/env bash
#
# DEBUGGING AID - not part of deploy or delete.
#
# Lists the Lake Formation permissions the CFN exec role holds on the
# S3 Tables catalog, the namespace (database) and the destination table.
# Run it as a data lake admin before each LF minimisation test: removing a
# grant from firehose.sh does NOT revoke a grant already made, so check the
# removed grant is really gone before re-running firehose.sh.
#
# Expected after a normal firehose.sh run:
#   catalog   (empty)
#   database  (empty)
#   table     ALL, with grant option
# An empty section means no grant on that resource. Catalog and database
# DESCRIBE were tested and found unnecessary (2026-12-16).
#
# ListPermissions needs a resource whenever a principal is given, hence one
# call per resource.
#
# Environment:
#   REGION   (optional) - defaults to eu-west-1
#   PROFILE  (optional) - AWS CLI profile to use

set -euo pipefail

REGION="${REGION:-eu-west-1}"
PROFILE="${PROFILE:-}"
S3TABLES_CATALOG="s3tablescatalog"

AWS_FLAGS=(--region "${REGION}" --no-cli-pager)
if [[ -n "${PROFILE}" ]]; then
    AWS_FLAGS+=(--profile "${PROFILE}")
fi

die() {
    echo "ERROR: $*" >&2
    exit 1
}

command -v jq >/dev/null || die "jq is required"

# Fail loudly on an expired session rather than reporting "no grants".
CALLER=$(aws sts get-caller-identity "${AWS_FLAGS[@]}" --query Arn --output text) \
    || die "AWS credentials not usable - run 'aws login'"
echo "caller:    ${CALLER}"

stack_output() {
    aws cloudformation describe-stacks \
        "${AWS_FLAGS[@]}" \
        --stack-name "$1" \
        --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" \
        --output text
}

ACCOUNT_ID=$(aws sts get-caller-identity "${AWS_FLAGS[@]}" --query Account --output text)
ROLE_ARN=$(stack_output explore-kinesis-cfn-bootstrap RoleArn)
TABLE_BUCKET=$(stack_output explore-kinesis-database TableBucketName)
NAMESPACE=$(stack_output explore-kinesis-database NamespaceName)
TABLE_NAME=$(stack_output explore-kinesis-database TableName)

for V in ROLE_ARN TABLE_BUCKET NAMESPACE TABLE_NAME; do
    if [[ -z "${!V}" || "${!V}" == "None" ]]; then
        die "could not resolve ${V} - are cfn-bootstrap and database deployed?"
    fi
done

CATALOG_ID="${ACCOUNT_ID}:${S3TABLES_CATALOG}/${TABLE_BUCKET}"

echo "exec role: ${ROLE_ARN}"
echo "catalog:   ${CATALOG_ID}"
echo "table:     ${NAMESPACE}.${TABLE_NAME}"

LABELS=(catalog database table)
RESOURCES=(
    "$(jq -nc --arg c "${CATALOG_ID}" '{Catalog: {Id: $c}}')"
    "$(jq -nc --arg c "${CATALOG_ID}" --arg db "${NAMESPACE}" \
        '{Database: {CatalogId: $c, Name: $db}}')"
    "$(jq -nc --arg c "${CATALOG_ID}" --arg db "${NAMESPACE}" --arg t "${TABLE_NAME}" \
        '{Table: {CatalogId: $c, DatabaseName: $db, Name: $t}}')"
)

for i in "${!LABELS[@]}"; do
    printf '\n== %s\n' "${LABELS[$i]}"
    aws lakeformation list-permissions \
        "${AWS_FLAGS[@]}" \
        --principal DataLakePrincipalIdentifier="${ROLE_ARN}" \
        --resource "${RESOURCES[$i]}" \
        --query 'PrincipalResourcePermissions[].{Permissions: join(`,`, Permissions), GrantOption: join(`,`, PermissionsWithGrantOption)}' \
        --output table
done
