#!/bin/sh
# 由官方 nginx 镜像的 /docker-entrypoint.sh 在启动前执行：
# 1) 探测证书决定 HTTP-only 还是 HTTPS；
# 2) 按 BASIC_AUTH_USER / BASIC_AUTH_HASH 生成 htpasswd（只作用于管理后台页面，不拦 Bearer JWT 的 API）。
set -eu

CONF_DIR=/etc/nginx/conf.d
SNIPPET_DIR=/etc/nginx/snippets
RUNTIME_DIR=/etc/nginx/runtime
CERT_DIR="${TLS_CERT_DIR:-/etc/nginx/certs}"

CERT_FILE="${TLS_CERT_FILE:-}"
KEY_FILE="${TLS_KEY_FILE:-}"

# 显式指定了证书路径却不存在：拒绝启动，不能静默降级为 HTTP
if [ -n "$CERT_FILE" ] || [ -n "$KEY_FILE" ]; then
  if [ -z "$CERT_FILE" ] || [ -z "$KEY_FILE" ] || [ ! -f "$CERT_FILE" ] || [ ! -f "$KEY_FILE" ]; then
    echo "[gateway] 已配置 TLS_CERT_FILE/TLS_KEY_FILE，但证书或私钥文件不存在：CERT=${CERT_FILE:-<空>} KEY=${KEY_FILE:-<空>}" >&2
    exit 1
  fi
fi

if [ -z "$CERT_FILE" ] && [ -f "$CERT_DIR/fullchain.pem" ] && [ -f "$CERT_DIR/privkey.pem" ]; then
  CERT_FILE="$CERT_DIR/fullchain.pem"
  KEY_FILE="$CERT_DIR/privkey.pem"
fi

if [ -z "$CERT_FILE" ] && [ -n "${TLS_DOMAIN:-}" ] \
   && [ -f "$CERT_DIR/live/$TLS_DOMAIN/fullchain.pem" ] \
   && [ -f "$CERT_DIR/live/$TLS_DOMAIN/privkey.pem" ]; then
  CERT_FILE="$CERT_DIR/live/$TLS_DOMAIN/fullchain.pem"
  KEY_FILE="$CERT_DIR/live/$TLS_DOMAIN/privkey.pem"
fi

rm -rf "$RUNTIME_DIR"
mkdir -p "$RUNTIME_DIR" "$CONF_DIR" "$SNIPPET_DIR"
rm -f "$CONF_DIR"/*.conf

if [ -n "$CERT_FILE" ] && [ -f "$CERT_FILE" ] && [ -n "$KEY_FILE" ] && [ -f "$KEY_FILE" ]; then
  cp "$CERT_FILE" "$RUNTIME_DIR/fullchain.pem"
  cp "$KEY_FILE" "$RUNTIME_DIR/privkey.pem"
  chmod 600 "$RUNTIME_DIR/privkey.pem"
  cp "$SNIPPET_DIR/https.conf" "$CONF_DIR/default.conf"
  echo "[gateway] TLS 已启用（证书：$CERT_FILE）"
else
  cp "$SNIPPET_DIR/http.conf" "$CONF_DIR/default.conf"
  echo "[gateway] 未找到 TLS 证书，按 HTTP 启动（监听 80）"
fi

if [ -n "${BASIC_AUTH_USER:-}" ] && [ -n "${BASIC_AUTH_HASH:-}" ]; then
  printf '%s:%s\n' "$BASIC_AUTH_USER" "$BASIC_AUTH_HASH" > /etc/nginx/.htpasswd
  # worker 进程以 nginx 用户读取；root:root 600 会导致认证通过后 500
  chown nginx:nginx /etc/nginx/.htpasswd
  chmod 600 /etc/nginx/.htpasswd
  cat > "$SNIPPET_DIR/basic-auth.conf" <<'EOF'
auth_basic "AI 助手平台管理后台";
auth_basic_user_file /etc/nginx/.htpasswd;
EOF
  echo "[gateway] Basic Auth 已启用（作用于管理后台页面）"
else
  : > "$SNIPPET_DIR/basic-auth.conf"
  echo "[gateway] 未配置 BASIC_AUTH_USER/BASIC_AUTH_HASH，Basic Auth 关闭"
fi
