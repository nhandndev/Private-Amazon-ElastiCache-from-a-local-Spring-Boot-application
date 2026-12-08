#!/bin/bash
set -euo pipefail
umask 077

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
cd "$(dirname "$0")"
mkdir -p target
log_dir=$(mktemp -d "$PWD/target/cloud-check.XXXXXX")
app_log="$log_dir/app.log"
result_log="$log_dir/result.log"
app_pid=
exec 3>&1

cleanup() {
    local result=$?
    if [[ -n "$app_pid" ]]; then
        kill "$app_pid" 2>/dev/null || true
        wait "$app_pid" 2>/dev/null || true
    fi
    if [[ "$result" -ne 0 ]]; then
        if [[ -f "$result_log" ]]; then
            cat "$result_log" >&3
        fi
        printf '\nFAIL. Kiem tra build.log, app.log va result.log trong thu muc ben duoi.\n' >&3
    fi
    printf '\nLogs: %s\n' "$log_dir" >&3
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo 'Dang build project...'
mvn -q -DskipTests package > "$log_dir/build.log" 2>&1

echo 'Dang khoi dong Spring Boot voi profile cloud...'
java -jar target/redis-product-lab-0.0.1-SNAPSHOT.jar \
    --spring.profiles.active=cloud \
    --server.address=127.0.0.1 --server.port=0 \
    --logging.level.org.springframework.cache.interceptor=TRACE > "$app_log" 2>&1 &
app_pid=$!

for ((attempt = 0; attempt < 60; attempt++)); do
    kill -0 "$app_pid" 2>/dev/null || exit 1
    if grep -q 'Started ProductLabApplication' "$app_log"; then
        break
    fi
    sleep 1
done
grep -q 'Started ProductLabApplication' "$app_log" || exit 1
port=$(sed -nE 's/.*Tomcat started on port ([0-9]+).*/\1/p' "$app_log" | tail -1)
[[ "$port" =~ ^[0-9]+$ ]] || exit 1
url="http://127.0.0.1:$port/products"

request() {
    curl --fail --silent --show-error --max-time 20 "$@"
}

count_reads() {
    awk -v message="DB_READ product id=$1" 'substr($0, length($0) - length(message) + 1) == message { count++ } END { print count + 0 }' "$app_log"
}

echo 'Dang test cache miss va cache hit...'
{
    echo 'GET /products — tao cache danh sach truoc khi ghi'
    request "$url" > /dev/null

    echo 'POST /products — tao san pham test'
    created=$(request -X POST -H 'Content-Type: application/json' \
        -d '{"name":"AWS Redis check","price":10000,"stock":1}' "$url")
    id=$(jq -er '.id | numbers' <<< "$created")
    product_url="$url/$id"
    echo 'GET /products — kiem tra san pham moi trong danh sach'
    request "$url" | jq -e --argjson id "$id" 'any(.[]; .id == $id and .price == 10000)' > /dev/null

    # H2 starts from ID 1 on a fresh run, so evict any old detail entry first.
    printf 'PUT /products/%s — cap nhat va xoa cache cu\n' "$id"
    request -X PUT -H 'Content-Type: application/json' \
        -d '{"name":"AWS Redis check","price":12000,"stock":1}' "$product_url" > /dev/null
    echo 'GET /products — kiem tra gia moi trong danh sach'
    request "$url" | jq -e --argjson id "$id" 'any(.[]; .id == $id and .price == 12000)' > /dev/null

    before=$(count_reads "$id")
    first=$(request "$product_url")
    after_first=$(count_reads "$id")
    printf 'GET 1: %s\nDB_READ moi: %s\n' "$first" "$((after_first - before))"

    second=$(request "$product_url")
    after_second=$(count_reads "$id")
    printf 'GET 2: %s\nDB_READ moi: %s\n' "$second" "$((after_second - after_first))"

    request -X DELETE "$product_url" > /dev/null
    echo 'GET /products — kiem tra san pham da bien mat khoi danh sach'
    request "$url" | jq -e --argjson id "$id" 'all(.[]; .id != $id)' > /dev/null

    [[ "$first" == "$second" && "$after_first" -eq $((before + 1)) && "$after_second" -eq "$after_first" ]]
    grep -Fq "Cache entry for key '$id' found in cache(s) [products]" "$app_log"
    echo 'PASS. GET 1 doc H2, GET 2 doc cache Redis.'
    echo 'PASS. Cache danh sach duoc cap nhat sau POST, PUT va DELETE.'
} > "$result_log" 2>&1
cat "$result_log"
