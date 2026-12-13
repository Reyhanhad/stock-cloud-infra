#!/usr/bin/env bash
set -euo pipefail
instance=${1:?Usage: deploy-ssm.sh INSTANCE REGION DOCUMENT SHA}
region=${2:?Missing region}
document=${3:?Missing document}
tag=${4:?Missing commit SHA}
[[ $tag =~ ^[0-9a-f]{40}$ ]] || { echo 'Invalid SHA'; exit 2; }
export AWS_PAGER=""
id=$(aws ssm send-command --region "$region" --instance-ids "$instance" \
  --document-name "$document" --parameters "ImageTag=$tag" --query 'Command.CommandId' --output text)
echo "SSM command: $id"
for _ in $(seq 1 90); do
  status=$(aws ssm get-command-invocation --region "$region" --command-id "$id" \
    --instance-id "$instance" --query Status --output text 2>/dev/null || true)
  case "$status" in
    Success|Failed|Cancelled|TimedOut|Cancelling)
      aws ssm get-command-invocation --region "$region" --command-id "$id" \
        --instance-id "$instance" --query '{Status:Status,Output:StandardOutputContent,Error:StandardErrorContent}'
      [[ $status == Success ]]
      exit $? ;;
  esac
  sleep 10
done
echo "Timed out waiting; inspect command $id in AWS SSM before retrying." >&2
exit 1
