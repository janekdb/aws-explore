#!/usr/bin/env bash
#
# Grant (or revoke) Lake Formation read access on the weather table so an
# IAM principal can query it in Athena. Defaults to the caller - run it as
# yourself (user/Janek, a data lake admin) to grant yourself read access.
#
# Being a data lake admin lets you manage permissions, not read data: an
# admin still needs SELECT on the table to query it.
#
# Grants (no grant option):
#   catalog   DESCRIBE           - see the table bucket's catalog in Athena
#   database  DESCRIBE           - see the namespace
#   table     SELECT, DESCRIBE   - read the schema and rows
#
# Grants live on the table bucket, so they disappear when the database stack
# is deleted - re-run after recreating it. grant-permissions is idempotent.
#
# Usage:
#   ./database/grant-table-reader.sh             # grant to the caller
#   ./database/grant-table-reader.sh --revoke    # revoke from the caller
#   PRINCIPAL=arn:aws:iam::...:role/x ./database/grant-table-reader.sh
#
# Athena (the IAM side still applies: athena:*, glue:Get*,
# lakeformation:GetDataAccess and a query result location):
#   SELECT * FROM "s3tablescatalog/explore-kinesis-database"."weather"."readings" LIMIT 10;
#
# Environment:
#   REGION     (optional) - defaults to eu-west-1
#   PROFILE    (optional) - AWS CLI profile to use
#   PRINCIPAL  (optional) - IAM user/role ARN; defaults to the caller

set -euo pipefail

REGION="${REGION:-eu-west-1}"
PROFILE="${PROFILE:-}"
S3TABLES_CATALOG="s3tablescatalog"

ACTION=grant
case "${1:-}" in
    "") ;;
    --revoke) ACTION=revoke ;;
    *) echo "usage: $0 [--revoke]" >&2; exit 2 ;;
esac

AWS_FLAGS=(--region "${REGION}" --no-cli-pager)
if [[ -n "${PROFILE}" ]]; then
    AWS_FLAGS+=(--profile "${PROFILE}")
fi

log() {
    printf '\n>>> %s\n' "$*"
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

command -v jq >/dev/null || die "jq is required"

# Fail loudly on an expired session.
CALLER=$(aws sts get-caller-identity "${AWS_FLAGS[@]}" --query Arn --output text) \
    || die "AWS credentials not usable - run 'aws login'"
ACCOUNT_ID=$(aws sts get-caller-identity "${AWS_FLAGS[@]}" --query Account --output text)

PRINCIPAL="${PRINCIPAL:-${CALLER}}"
case "${PRINCIPAL}" in
    arn:aws:iam::*:user/*|arn:aws:iam::*:role/*) ;;
    *) die "principal must be an IAM user or role ARN, got ${PRINCIPAL}
       (an assumed-role session ARN can't be granted - set PRINCIPAL to the role ARN)" ;;
esac

db_output() {
    aws cloudformation describe-stacks \
        "${AWS_FLAGS[@]}" \
        --stack-name explore-kinesis-database \
        --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" \
        --output text
}

TABLE_BUCKET=$(db_output TableBucketName)
NAMESPACE=$(db_output NamespaceName)
TABLE_NAME=$(db_output TableName)

for V in TABLE_BUCKET NAMESPACE TABLE_NAME; do
    if [[ -z "${!V}" || "${!V}" == "None" ]]; then
        die "could not resolve ${V} - is explore-kinesis-database deployed?"
    fi
done

CATALOG_ID="${ACCOUNT_ID}:${S3TABLES_CATALOG}/${TABLE_BUCKET}"

echo "    caller:    ${CALLER}"
echo "    principal: ${PRINCIPAL}"
echo "    catalog:   ${CATALOG_ID}"
echo "    table:     ${NAMESPACE}.${TABLE_NAME}"
echo "    action:    ${ACTION}"

lf() {
    local label="$1" resource="$2"; shift 2
    log "${ACTION} $* on ${label}"
    aws lakeformation "${ACTION}-permissions" \
        "${AWS_FLAGS[@]}" \
        --principal DataLakePrincipalIdentifier="${PRINCIPAL}" \
        --resource "${resource}" \
        --permissions "$@"
    echo "    done"
}

lf "catalog ${CATALOG_ID}" \
    "$(jq -nc --arg c "${CATALOG_ID}" '{Catalog: {Id: $c}}')" \
    DESCRIBE
lf "database ${NAMESPACE}" \
    "$(jq -nc --arg c "${CATALOG_ID}" --arg db "${NAMESPACE}" \
        '{Database: {CatalogId: $c, Name: $db}}')" \
    DESCRIBE
lf "table ${NAMESPACE}.${TABLE_NAME}" \
    "$(jq -nc --arg c "${CATALOG_ID}" --arg db "${NAMESPACE}" --arg t "${TABLE_NAME}" \
        '{Table: {CatalogId: $c, DatabaseName: $db, Name: $t}}')" \
    SELECT DESCRIBE

log "Done. In Athena:"
echo "    SELECT * FROM \"${S3TABLES_CATALOG}/${TABLE_BUCKET}\".\"${NAMESPACE}\".\"${TABLE_NAME}\" LIMIT 10;"
