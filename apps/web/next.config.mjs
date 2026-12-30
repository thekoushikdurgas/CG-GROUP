export default {
  experimental: { externalDir: true, cpus: 2 },
  async rewrites() {
    return [{source:'/v1/:path*', destination:'http://127.0.0.1:8100/v1/:path*'}]
  }
}
