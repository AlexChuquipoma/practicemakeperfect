#!/bin/bash
set -e

echo "============================================"
echo "  Preparando base de datos PostgreSQL..."
echo "============================================"

# Solo inicializamos si el cluster no existe (primera ejecucion)
if [ ! -s /var/lib/postgresql/data/PG_VERSION ]; then
    echo "[INFO] Primera ejecucion — inicializando cluster PostgreSQL..."

    chown -R postgres:postgres /var/lib/postgresql/data

    # initdb crea el cluster de base de datos
    su postgres -c "/usr/lib/postgresql/16/bin/initdb -D /var/lib/postgresql/data"

    # Arrancamos PostgreSQL temporalmente para crear el usuario y la base de datos
    su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data \
        -o '-c listen_addresses=localhost' \
        -w start"

    # Creamos el usuario y la base de datos de la aplicacion
    su postgres -c "psql --command=\"CREATE USER inventario_user WITH PASSWORD 'inventario_pass';\""
    su postgres -c "psql --command=\"CREATE DATABASE inventario OWNER inventario_user;\""

    echo "[INFO] Base de datos 'inventario' creada correctamente."

    # Detenemos PostgreSQL — Supervisor lo volvera a levantar
    su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data \
        -m fast -w stop"
else
    echo "[INFO] Cluster PostgreSQL ya inicializado — omitiendo initdb."
fi

chown -R postgres:postgres /var/lib/postgresql/data

echo "[INFO] Iniciando Supervisor (gestiona PostgreSQL, Spring Boot y Nginx)..."
exec /usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf
