#!/bin/bash
set -e

echo "[start-spring] Esperando que PostgreSQL este listo..."

# Polling con pg_isready hasta que PostgreSQL acepte conexiones
until pg_isready -h localhost -p 5432 -U inventario_user -q; do
    echo "[start-spring] PostgreSQL aun no esta listo — reintentando en 2s..."
    sleep 2
done

echo "[start-spring] PostgreSQL listo. Iniciando Spring Boot en el puerto 5000..."
exec java -jar /app/inventario.jar
