REGION=eu-west-1
if ! aws sts get-caller-identity --no-cli-pager >/dev/null 2>&1; then
  echo "AWS credentials invalid or expired — run 'aws login'" >&2
  exit 1
fi
for S in foundations cfn-bootstrap lake-formation storage app database firehose; do
  printf '%-32s ' "explore-kinesis-$S"
  aws cloudformation describe-stacks \
    --stack-name "explore-kinesis-$S" --region "$REGION" \
    --query 'Stacks[0].StackStatus' --output text 2>/dev/null \
    --no-cli-pager \
    || echo "NOT_DEPLOYED"
done