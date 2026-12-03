import { ValidationPipe } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import type { Server } from 'http';
import { AppModule } from './app.module';
import { JsonLogger } from './json-logger';

async function bootstrap() {
  const app = await NestFactory.create(AppModule, {
    logger: new JsonLogger('checkout'),
  });
  app.useGlobalPipes(new ValidationPipe());
  app.enableShutdownHooks();

  // El idle timeout de los ALB es de 60 s, y Node cierra las conexiones inactivas a los 5 s. Si el
  // ALB reusa una conexión que Node está cerrando, responde 502. Por eso Node las mantiene 65 s,
  // más que el ALB, y headersTimeout queda un segundo por encima del keep-alive.
  const server: Server = app.getHttpServer();
  server.keepAliveTimeout = 65 * 1000;
  server.headersTimeout = 66 * 1000;

  // Al recibir SIGTERM, Nest cierra el servidor con close(), que corta solo las conexiones
  // inactivas de ese momento. Una con un request en curso quedaría abierta 66 s después de la
  // respuesta, más que los 30 s que ECS espera antes del SIGKILL. Por eso, ya cerrando, cada
  // respuesta que termina cierra las conexiones que quedaron inactivas.
  server.on('request', (_req, res) => {
    res.on('finish', () => {
      if (!server.listening) server.closeIdleConnections();
    });
  });

  const port = process.env.PORT || 8080;
  await app.listen(port);
}
bootstrap();
