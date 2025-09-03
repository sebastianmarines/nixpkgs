metaDir=/etc/ec2-metadata
mkdir -p "$metaDir"
chmod 0755 "$metaDir"
rm -f "$metaDir/*"

IMDS_IPV4="169.254.169.254"
IMDS_IPV6="fd00:ec2::254"
IMDS_ENDPOINT=""

detect_imds_endpoint() {
  echo "Detecting available IMDS endpoint..."

  if curl --silent --fail -X PUT --connect-timeout 1 -o /dev/null \
     -H "X-aws-ec2-metadata-token-ttl-seconds: 600" \
     "http://[${IMDS_IPV6}]:80/latest/api/token" 2>/dev/null; then
    IMDS_ENDPOINT="[${IMDS_IPV6}]:80"
    echo "Using IPv6 IMDS endpoint: ${IMDS_IPV6}"
    return 0
  fi

  response_code=$(curl --silent --write-out "%{http_code}" --connect-timeout 1 -o /dev/null \
                   "http://[${IMDS_IPV6}]:80/latest/meta-data/" 2>/dev/null)
  if [ "$response_code" = "401" ] || [ "$response_code" = "200" ]; then
    IMDS_ENDPOINT="[${IMDS_IPV6}]:80"
    echo "Using IPv6 IMDS endpoint: ${IMDS_IPV6}"
    return 0
  fi

  response_code=$(curl --silent --write-out "%{http_code}" --connect-timeout 1 -o /dev/null \
                   "http://${IMDS_IPV4}/latest/meta-data/" 2>/dev/null)
  if [ "$response_code" = "401" ] || [ "$response_code" = "200" ]; then
    IMDS_ENDPOINT="${IMDS_IPV4}"
    echo "Using IPv4 IMDS endpoint: ${IMDS_IPV4}"
    return 0
  fi

  echo "ERROR: No IMDS endpoint available (tried IPv4 and IPv6)"
  return 1
}

get_imds_token() {
  # retry-delay of 1 selected to give the system a second to get going,
  # but not add a lot to the bootup time
  curl \
    --silent \
    --show-error \
    --retry 3 \
    --retry-delay 1 \
    --fail \
    -X PUT \
    --connect-timeout 1 \
    -H "X-aws-ec2-metadata-token-ttl-seconds: 600" \
    "http://${IMDS_ENDPOINT}/latest/api/token"
}

preflight_imds_token() {
  # retry-delay of 1 selected to give the system a second to get going,
  # but not add a lot to the bootup time
  curl \
    --silent \
    --show-error \
    --retry 3 \
    --retry-delay 1 \
    --fail \
    --connect-timeout 1 \
    -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" \
    -o /dev/null \
    "http://${IMDS_ENDPOINT}/1.0/meta-data/instance-id"
}

if ! detect_imds_endpoint; then
  exit 1
fi

try=1
while [ $try -le 3 ]; do
  echo "(attempt $try/3) getting an EC2 instance metadata service v2 token..."
  IMDS_TOKEN=$(get_imds_token) && break
  try=$((try + 1))
  sleep 1
done

if [ "$IMDS_TOKEN" == "" ]; then
  echo "failed to fetch an IMDS2v token."
fi

try=1
while [ $try -le 10 ]; do
  echo "(attempt $try/10) validating the EC2 instance metadata service v2 token..."
  preflight_imds_token && break
  try=$((try + 1))
  sleep 1
done

echo "getting EC2 instance metadata..."

get_imds() {
  # --fail to avoid populating missing files with 404 HTML response body
  # || true to allow the script to continue even when encountering a 404
  curl --silent --show-error --fail --header "X-aws-ec2-metadata-token: $IMDS_TOKEN" "$@" || true
}

get_imds -o "$metaDir/ami-manifest-path" "http://${IMDS_ENDPOINT}/1.0/meta-data/ami-manifest-path"
(umask 077 && get_imds -o "$metaDir/user-data" "http://${IMDS_ENDPOINT}/1.0/user-data")
get_imds -o "$metaDir/hostname" "http://${IMDS_ENDPOINT}/1.0/meta-data/hostname"

# Check if SSH keys are available before attempting to fetch
if curl --silent --fail --header "X-aws-ec2-metadata-token: $IMDS_TOKEN" \
   --connect-timeout 1 -o /dev/null \
   "http://${IMDS_ENDPOINT}/1.0/meta-data/public-keys/" 2>/dev/null; then
  get_imds -o "$metaDir/public-keys-0-openssh-key" "http://${IMDS_ENDPOINT}/1.0/meta-data/public-keys/0/openssh-key"
else
  echo "No SSH keys available in instance metadata"
  touch "$metaDir/public-keys-0-openssh-key"
fi
