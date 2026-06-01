# ==============================
# ETAPA 1: COMPILACION
# ==============================
FROM maven:3.9.8-eclipse-temurin-21 AS build

WORKDIR /build

# Copiamos primero el pom.xml para aprovechar la cache de Docker:
# si el codigo fuente cambia pero las dependencias no, Docker reutiliza
# la capa de descarga y el build es mucho mas rapido.
COPY pom.xml .

# Descargamos todas las dependencias antes de copiar el codigo
RUN mvn dependency:go-offline -B

# Ahora copiamos el codigo fuente y compilamos
COPY src ./src
RUN mvn clean package -DskipTests -B


# ==============================
# ETAPA 2: EJECUCION
# ==============================
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Instalamos: Java 21 (runtime), Nginx, PostgreSQL 16, Supervisor y utilidades
RUN apt-get update && apt-get install -y \
    openjdk-21-jre-headless \
    nginx \
    postgresql \
    postgresql-contrib \
    postgresql-client \
    supervisor \
    curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Copiamos el JAR generado en la etapa de compilacion
COPY --from=build /build/target/*.jar /app/inventario.jar

# Eliminamos la configuracion por defecto de Nginx para evitar conflictos de puertos
RUN rm -f /etc/nginx/sites-enabled/default \
    && rm -f /etc/nginx/sites-available/default \
    && rm -f /etc/nginx/conf.d/default.conf

# Copiamos nuestra configuracion personalizada de Nginx
COPY nginx.conf /etc/nginx/sites-available/inventario.conf
RUN ln -s /etc/nginx/sites-available/inventario.conf /etc/nginx/sites-enabled/inventario.conf

# Copiamos configuraciones de Supervisor y scripts de arranque
COPY supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY docker-entrypoint.sh /app/docker-entrypoint.sh
COPY start-spring.sh /app/start-spring.sh

# Permisos de ejecucion para los scripts
RUN chmod +x /app/docker-entrypoint.sh /app/start-spring.sh

# Preparamos el directorio de datos de PostgreSQL con el propietario correcto
RUN mkdir -p /var/lib/postgresql/data \
    && chown -R postgres:postgres /var/lib/postgresql

# Puerto expuesto: Nginx actua como punto de entrada en el puerto 80
EXPOSE 80

# Volumen para persistencia de datos de PostgreSQL entre reinicios del contenedor
VOLUME ["/var/lib/postgresql/data"]

# Script de entrada: inicializa PostgreSQL y arranca Supervisor
ENTRYPOINT ["/app/docker-entrypoint.sh"]
