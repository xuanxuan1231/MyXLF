/**
 * MyXLF 下载主页 Worker。
 *
 * 页面、样式、脚本和图标都打包在这个 Worker 里，不占用 R2 对象空间。
 * 路由只接管 `myxlf.helloswx.top/`，所以 `/manifest.json` 和
 * `/releases/...` 下的 APK 仍然直接由 R2 自定义域名提供。
 */

import landingHtml from "./index.html";

const SECURITY_HEADERS = {
  "content-security-policy":
    "default-src 'self'; img-src 'self' data:; style-src 'unsafe-inline'; " +
    "script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; " +
    "form-action 'none'; frame-ancestors 'none'",
  "referrer-policy": "strict-origin-when-cross-origin",
  "x-content-type-options": "nosniff",
};

export default {
  async fetch(request) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", {
        status: 405,
        headers: { allow: "GET, HEAD", ...SECURITY_HEADERS },
      });
    }

    return new Response(request.method === "HEAD" ? null : landingHtml, {
      headers: {
        ...SECURITY_HEADERS,
        "content-type": "text/html; charset=utf-8",
        "cache-control": "public, max-age=300, must-revalidate",
      },
    });
  },
};
