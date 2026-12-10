import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const UPDATES_DIR = path.resolve(__dirname, '..', '..', 'updates');

export async function healthRoutes(fastify, options) {
  fastify.get('/health', async (req, reply) => {
    return {
      status: 'ok',
      service: 'homespace',
      version: '1.0.0',
      serverTime: new Date().toISOString(),
    };
  });

  fastify.get('/app/latest.apk', async (req, reply) => {
    const apkPath = path.join(UPDATES_DIR, 'app-release.apk');
    if (!fs.existsSync(apkPath)) {
      return reply.code(404).send({
        error: {
          code: 'APK_NOT_FOUND',
          message: 'No APK release file found on server.',
        },
      });
    }
    const stat = fs.statSync(apkPath);
    reply.code(200);
    reply.header('Content-Type', 'application/vnd.android.package-archive');
    reply.header('Content-Length', stat.size);
    reply.header('Content-Disposition', 'attachment; filename="homespace-latest.apk"');
    return reply.send(fs.createReadStream(apkPath));
  });
}
