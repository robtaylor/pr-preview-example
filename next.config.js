/** @type {import('next').NextConfig} */
const nextConfig = {
  // Enable standalone output for Docker
  output: 'standalone',

  // Trust proxy for Cloud Run
  experimental: {
    serverActions: {
      allowedOrigins: ['*.example.com', 'localhost:3000']
    }
  }
}

module.exports = nextConfig
