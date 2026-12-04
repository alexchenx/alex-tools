#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx 源码安装设置，运行前可修改安装目录。
NGINX_VERSION="1.30.8"
PREFIX="/data/app/nginx"
SRC_DIR="/usr/local/src"

NGINX_TARBALL="nginx-${NGINX_VERSION}.tar.gz"
NGINX_URL="https://nginx.org/download/${NGINX_TARBALL}"
BUILD_DIR="${SRC_DIR}/nginx-${NGINX_VERSION}"

if [[ "${EUID}" -ne 0 ]]; then
    echo "请使用 root 用户运行此脚本" >&2
    exit 1
fi

# 仅支持 CentOS 7 和 Ubuntu 20、22、24、26。
if [[ ! -r /etc/os-release ]]; then
    echo "无法识别操作系统" >&2
    exit 1
fi
# shellcheck disable=SC1091
source /etc/os-release
case "${ID}:${VERSION_ID}" in
    centos:7*|ubuntu:20.*|ubuntu:22.*|ubuntu:24.*|ubuntu:26.*) ;;
    *)
        echo "不支持的操作系统：${PRETTY_NAME:-${ID} ${VERSION_ID}}" >&2
        echo "支持：CentOS 7、Ubuntu 20、22、24、26" >&2
        exit 1
        ;;
esac

if [[ "${ID}" == "ubuntu" ]]; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends \
        build-essential ca-certificates curl libpcre2-dev zlib1g-dev libssl-dev
else
    yum install -y gcc gcc-c++ make ca-certificates curl pcre2-devel zlib-devel openssl-devel
fi

if ! id nginx >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /sbin/nologin nginx
fi

mkdir -p "${SRC_DIR}"
cd "${SRC_DIR}"
if [[ ! -f "${NGINX_TARBALL}" ]]; then
    curl -fL --retry 3 -o "${NGINX_TARBALL}" "${NGINX_URL}"
fi

if [[ ! -d "${BUILD_DIR}" ]]; then
    tar -xzf "${NGINX_TARBALL}"
fi

cd "${BUILD_DIR}"
# configure 参数说明：
# --prefix：Nginx 的基础安装目录。
# --sbin-path：nginx 可执行文件的位置。
# --conf-path：主配置文件 nginx.conf 的位置。
# --pid-path：主进程 PID 文件的位置。
# --error-log-path：错误日志的默认位置。
# --http-log-path：HTTP 访问日志的默认位置。
# --lock-path：接受连接锁文件的位置。
# --with-compat：允许动态模块与当前编译版本保持兼容。
# --with-pcre-jit：启用 PCRE JIT，加快正则表达式匹配。
# --with-threads：启用线程池支持，适合文件和代理 I/O 场景。
# --with-http_ssl_module：启用 HTTPS 和 TLS。
# --with-http_v2_module：启用 HTTP/2。
# --with-http_realip_module：启用真实客户端 IP 替换功能，配合 Cloudflare 使用。
# --with-http_stub_status_module：提供基础运行状态页面。
# --with-stream：启用 TCP/UDP 四层代理。
# --with-stream_ssl_module：启用 stream 层 TLS。
# --with-stream_realip_module：启用 stream 层真实客户端 IP 支持。
./configure \
    --prefix="${PREFIX}" \
    --sbin-path="${PREFIX}/sbin/nginx" \
    --conf-path="${PREFIX}/conf/nginx.conf" \
    --pid-path="${PREFIX}/logs/nginx.pid" \
    --error-log-path="${PREFIX}/logs/error.log" \
    --http-log-path="${PREFIX}/logs/access.log" \
    --lock-path="${PREFIX}/logs/nginx.lock" \
    --with-compat \
    --with-pcre-jit \
    --with-threads \
    --with-http_ssl_module \
    --with-http_v2_module \
    --with-http_realip_module \
    --with-http_stub_status_module \
    --with-stream \
    --with-stream_ssl_module \
    --with-stream_realip_module

make -j"$(nproc)"
make install

mkdir -p "${PREFIX}/conf/conf.d" "${PREFIX}/conf/stream.d" "${PREFIX}/conf/examples" "${PREFIX}/logs"

# 重复安装时保留已有主配置，便于回滚或对比。
if [[ -f "${PREFIX}/conf/nginx.conf" ]]; then
    cp -- "${PREFIX}/conf/nginx.conf" "${PREFIX}/conf/nginx.conf.bak.$(date +%Y%m%d%H%M%S)"
fi

cat > "${PREFIX}/conf/cloudflare-realip.conf" <<'EOF'
# Cloudflare 会把原始客户端地址放在 CF-Connecting-IP 请求头中。
# Cloudflare 发布新的网段后，应同步更新下面的地址列表。
real_ip_header CF-Connecting-IP;
real_ip_recursive on;
set_real_ip_from 173.245.48.0/20;
set_real_ip_from 103.21.244.0/22;
set_real_ip_from 103.22.200.0/22;
set_real_ip_from 103.31.4.0/22;
set_real_ip_from 141.101.64.0/18;
set_real_ip_from 108.162.192.0/18;
set_real_ip_from 190.93.240.0/20;
set_real_ip_from 188.114.96.0/20;
set_real_ip_from 197.234.240.0/22;
set_real_ip_from 198.41.128.0/17;
set_real_ip_from 162.158.0.0/15;
set_real_ip_from 104.16.0.0/13;
set_real_ip_from 104.24.0.0/14;
set_real_ip_from 172.64.0.0/13;
set_real_ip_from 131.0.72.0/22;
set_real_ip_from 2400:cb00::/32;
set_real_ip_from 2606:4700::/32;
set_real_ip_from 2803:f800::/32;
set_real_ip_from 2405:b500::/32;
set_real_ip_from 2405:8100::/32;
set_real_ip_from 2a06:98c0::/29;
set_real_ip_from 2c0f:f248::/32;
EOF

# 生成 Nginx 主配置文件。
cat > "${PREFIX}/conf/nginx.conf" <<'EOF'
# 运行 Nginx 的系统用户。
user nginx;
# 自动使用 CPU 核数创建工作进程。
worker_processes auto;
# 提高工作进程可打开的文件描述符上限。
worker_rlimit_nofile 65535;
# 主进程 PID 文件。
pid logs/nginx.pid;

events {
    # 每个工作进程允许同时处理的连接数。
    worker_connections 4096;
    # Linux 使用 epoll 提高高并发连接下的事件处理效率。
    use epoll;
    # 尽可能一次接收多个新连接。
    multi_accept on;
}

http {
    # MIME 类型定义。
    include mime.types;
    default_type application/octet-stream;
    # 启用高效文件发送。
    sendfile on;
    # 配合 sendfile 减少小数据包数量。
    tcp_nopush on;
    # 保持交互请求的低延迟。
    tcp_nodelay on;
    keepalive_timeout 65;
    keepalive_requests 1000;

    # 隐藏 Nginx 版本号，减少指纹信息泄露。
    server_tokens off;
    # 限制单次请求体大小，按业务需要调整。
    client_max_body_size 20m;
    client_header_timeout 15s;
    client_body_timeout 30s;
    send_timeout 30s;
    reset_timedout_connection on;

    # 缓存常用文件元数据，减少频繁 stat 调用。
    open_file_cache max=10000 inactive=30s;
    open_file_cache_valid 60s;
    open_file_cache_min_uses 2;
    open_file_cache_errors on;

    # 隐藏后端服务常见的技术栈响应头。
    proxy_hide_header Server;
    proxy_hide_header X-Powered-By;

    # 对文本类响应启用压缩，减少网络传输量。
    gzip on;
    gzip_comp_level 5;
    gzip_min_length 1024;
    gzip_vary on;
    gzip_types text/plain text/css text/xml application/json application/javascript application/xml application/rss+xml image/svg+xml;

    # 默认访问日志格式，保留常用 combined 格式字段。
    # escape=json 会对字段中的特殊字符进行 JSON 转义。
    # 三个统计字段追加在原有字段末尾。
    log_format main escape=json
        '$remote_addr - $remote_user [$time_local] "$request" '
        '$status $body_bytes_sent "$http_referer" "$http_user_agent" '
        '"$request_time" "$upstream_addr" "$upstream_response_time"';

    # 可选 JSON 日志格式，默认不启用。
    # 启用时请取消下面各行注释，并把 access_log 的格式名改为 json。
    # log_format json escape=json
    #     '{"remote_addr":"$remote_addr",'
    #     '"remote_user":"$remote_user",'
    #     '"time_local":"$time_local",'
    #     '"request":"$request",'
    #     '"status":$status,'
    #     '"body_bytes_sent":$body_bytes_sent,'
    #     '"http_referer":"$http_referer",'
    #     '"http_user_agent":"$http_user_agent",'
    #     '"request_time":"$request_time",'
    #     '"upstream_addr":"$upstream_addr",'
    #     '"upstream_response_time":"$upstream_response_time"}';
    access_log logs/access.log main;

    # Cloudflare 真实客户端地址识别配置。
    include cloudflare-realip.conf;
    # HTTP 站点配置目录。
    include conf.d/*.conf;
}

# TCP 和 UDP 四层代理配置目录。
stream {
    include stream.d/*.conf;
}
EOF

cat > "${PREFIX}/conf/examples/http.conf" <<'EOF'
# HTTP 反向代理示例，请按实际情况修改域名和后端地址。
server {
    listen 80;
    server_name example.com;

    location / {
        proxy_pass http://127.0.0.1:8080;
        # 将原始请求信息传递给后端应用。
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
EOF

cat > "${PREFIX}/conf/examples/https.conf" <<'EOF'
# HTTPS 反向代理示例，请先准备证书和私钥。
server {
    listen 443 ssl;
    http2 on;
    server_name example.com;

    ssl_certificate /etc/nginx/ssl/example.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/example.com/privkey.pem;
    # 仅启用当前仍被广泛支持的 TLS 版本。
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;
    ssl_session_tickets off;
    # TLS 1.3 使用自身的密码套件协商机制。
    ssl_prefer_server_ciphers off;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
EOF

cat > "${PREFIX}/conf/examples/http-redirect.conf" <<'EOF'
# 将 http://example.com 和 https://example.com 跳转到 https://www.example.com。
# HTTPS 监听必须配置证书，否则 Nginx 无法完成 TLS 握手。
server {
    listen 80;
    server_name example.com;
    return 301 https://www.example.com$request_uri;
}

server {
    listen 443 ssl;
    server_name example.com;

    ssl_certificate /etc/nginx/ssl/example.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/example.com/privkey.pem;

    return 301 https://www.example.com$request_uri;
}
EOF

cat > "${PREFIX}/conf/examples/ws.conf" <<'EOF'
# WebSocket 反向代理示例，Upgrade 和 Connection 请求头不可省略。
map $http_upgrade $connection_upgrade {
    default upgrade;
    '' close;
}

server {
    listen 80;
    server_name ws.example.com;

    location / {
        proxy_pass http://127.0.0.1:9000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
}
EOF

cat > "${PREFIX}/conf/examples/tcp.conf" <<'EOF'
# TCP 四层代理示例，修改地址后复制到 stream.d 目录。
server {
    listen 3307;
    proxy_connect_timeout 5s;
    proxy_timeout 1h;
    proxy_pass 127.0.0.1:3306;
}
EOF

cat > "${PREFIX}/conf/examples/allow-deny.conf" <<'EOF'
# allow 和 deny 访问控制示例。
# 先允许办公网段和单个管理地址，再拒绝其他所有客户端。
# 请根据实际网络修改地址，避免把自己锁在站点外。
server {
    listen 80;
    server_name admin.example.com;

    allow 192.168.1.0/24;
    allow 203.0.113.10;
    deny all;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}

# 只限制某个路径时，将 allow 和 deny 放到 location 中。
# location /internal/ {
#     allow 10.0.0.0/8;
#     deny all;
#     proxy_pass http://127.0.0.1:8080;
# }
EOF

# 建立标准路径软连接。已有真实目录会先备份。
if [[ -d /etc/nginx && ! -L /etc/nginx ]]; then
    mv /etc/nginx "/etc/nginx.backup.$(date +%Y%m%d%H%M%S)"
fi
ln -sfn "${PREFIX}" /etc/nginx
ln -sfn "${PREFIX}/sbin/nginx" /usr/local/sbin/nginx

"${PREFIX}/sbin/nginx" -t

# 创建 systemd 守护进程服务，并设置开机自动启动。
if command -v systemctl >/dev/null 2>&1; then
    cat > /etc/systemd/system/nginx.service <<EOF
[Unit]
Description=Nginx Web Server
After=network-online.target
Wants=network-online.target

[Service]
Type=forking
PIDFile=${PREFIX}/logs/nginx.pid
LimitNOFILE=65535
ExecStartPre=${PREFIX}/sbin/nginx -t -c ${PREFIX}/conf/nginx.conf
ExecStart=${PREFIX}/sbin/nginx -c ${PREFIX}/conf/nginx.conf
ExecReload=${PREFIX}/sbin/nginx -s reload
ExecStop=${PREFIX}/sbin/nginx -s quit
PrivateTmp=true
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable nginx
    if systemctl is-active --quiet nginx; then
        systemctl restart nginx
    else
        systemctl start nginx
    fi
else
    echo "未找到 systemctl，已生成配置但未注册守护进程服务。" >&2
fi

cat <<EOF
Nginx ${NGINX_VERSION} 已安装到 ${PREFIX}。
配置文件：${PREFIX}/conf/nginx.conf
示例配置：${PREFIX}/conf/examples/
systemd 服务：nginx（已设置开机自启）
启用 HTTP：cp ${PREFIX}/conf/examples/http.conf ${PREFIX}/conf/conf.d/
启用 TCP：cp ${PREFIX}/conf/examples/tcp.conf ${PREFIX}/conf/stream.d/
EOF
