#!/usr/bin/env bash
# Restore the database from a nightly backup in OCI Object Storage.
# Run ON the server as the admin user (it uses the cluster-admin kubeconfig):
#
#   sudo /opt/specforge/restore.sh                # list available backups
#   sudo /opt/specforge/restore.sh latest         # restore the newest one
#   sudo /opt/specforge/restore.sh specforge-20261214T023000Z.dump
#
# Steps: stop everything that writes (api, worker, beat) -> a one-off Job
# downloads the dump with rclone (instance principal) and runs
# pg_restore --clean --if-exists -> start the app again -> print /ready.
set -euo pipefail

ns=specforge
k="k3s kubectl -n $ns"
image_pg=pgvector/pgvector:pg16
image_rclone=rclone/rclone:1.76.1

cfg() { $k get configmap specforge-backup -o "jsonpath={.data.$1}"; }
bucket=$(cfg bucket)

rclone_env() {
  cat <<EOF
            - { name: HOME, value: /tmp }
            - { name: RCLONE_CONFIG, value: /tmp/rclone.conf }
            - { name: RCLONE_CONFIG_OOS_TYPE, value: oracleobjectstorage }
            - { name: RCLONE_CONFIG_OOS_PROVIDER, value: instance_principal_auth }
            - { name: RCLONE_CONFIG_OOS_NAMESPACE, value: "$(cfg namespace)" }
            - { name: RCLONE_CONFIG_OOS_COMPARTMENT, value: "$(cfg compartment)" }
            - { name: RCLONE_CONFIG_OOS_REGION, value: "$(cfg region)" }
EOF
}

list_backups() {
  $k run "rclone-ls-$RANDOM" --rm -i --restart=Never --quiet --image="$image_rclone" \
    --overrides="$(cat <<EOF
{"spec":{"containers":[{"name":"ls","image":"$image_rclone",
  "args":["lsf","oos:$bucket/postgres"],
  "env":[{"name":"HOME","value":"/tmp"},{"name":"RCLONE_CONFIG","value":"/tmp/rclone.conf"},
    {"name":"RCLONE_CONFIG_OOS_TYPE","value":"oracleobjectstorage"},
    {"name":"RCLONE_CONFIG_OOS_PROVIDER","value":"instance_principal_auth"},
    {"name":"RCLONE_CONFIG_OOS_NAMESPACE","value":"$(cfg namespace)"},
    {"name":"RCLONE_CONFIG_OOS_COMPARTMENT","value":"$(cfg compartment)"},
    {"name":"RCLONE_CONFIG_OOS_REGION","value":"$(cfg region)"}],
  "securityContext":{"runAsNonRoot":true,"runAsUser":65534,"allowPrivilegeEscalation":false,
    "capabilities":{"drop":["ALL"]},"seccompProfile":{"type":"RuntimeDefault"}}}]}}
EOF
)" | sort
}

if [ $# -eq 0 ]; then
  echo "Backups in oos:$bucket/postgres :"
  list_backups
  exit 0
fi

object="$1"
if [ "$object" = latest ]; then
  object=$(list_backups | grep -E '^specforge-.*\.dump$' | tail -n 1)
fi
[[ "$object" =~ ^specforge-[0-9TZ]+\.dump$ ]] || { echo "not a backup name: $object" >&2; exit 1; }

read -r -p "Restore $object over the LIVE database? Type 'restore' to continue: " answer
[ "$answer" = restore ] || { echo "aborted"; exit 1; }

echo "==> stopping writers"
replicas_api=$($k get deploy api -o jsonpath='{.spec.replicas}')
$k scale deploy/api deploy/worker deploy/beat --replicas=0
$k wait --for=delete pod -l 'app.kubernetes.io/name in (api,worker,beat)' --timeout=180s || true

job="pg-restore-$(date +%s)"
echo "==> running $job"
cat <<EOF | $k apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: $job
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 3600
  template:
    metadata:
      labels:
        app.kubernetes.io/name: pg-restore
        specforge/db-client: "true"
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 999
        runAsGroup: 999
        fsGroup: 999
        seccompProfile: { type: RuntimeDefault }
      initContainers:
        - name: download
          image: $image_rclone
          args: ["copyto", "oos:$bucket/postgres/$object", "/backup/restore.dump", "-v"]
          env:
$(rclone_env)
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: { drop: ["ALL"] }
          volumeMounts:
            - { name: backup, mountPath: /backup }
            - { name: tmp, mountPath: /tmp }
      containers:
        - name: restore
          image: $image_pg
          command: ["/bin/sh", "-ec"]
          args:
            - pg_restore --clean --if-exists --no-owner --exit-on-error -h postgres -U specforge -d specforge /backup/restore.dump
          env:
            - name: PGPASSWORD
              valueFrom: { secretKeyRef: { name: specforge-db, key: password } }
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: { drop: ["ALL"] }
          volumeMounts:
            - { name: backup, mountPath: /backup }
      volumes:
        - { name: backup, emptyDir: { sizeLimit: 2Gi } }
        - { name: tmp, emptyDir: {} }
EOF

status=0
$k wait --for=condition=complete "job/$job" --timeout=900s || status=1
$k logs "job/$job" --all-containers --tail=100 || true

echo "==> starting the app again"
$k scale deploy/api --replicas="${replicas_api:-1}"
$k scale deploy/worker deploy/beat --replicas=1
$k rollout status deploy/api --timeout=300s

if [ $status -ne 0 ]; then
  echo "RESTORE FAILED (the app was restarted on the unchanged database)" >&2
  exit 1
fi
echo "==> restored $object"
curl -fsS "https://$($k get ingress specforge -o jsonpath='{.spec.rules[0].host}')/ready" && echo
