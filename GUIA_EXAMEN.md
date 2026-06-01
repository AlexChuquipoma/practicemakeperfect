# GUÍA DE EXAMEN — Contenerización Spring Boot + Nginx + PostgreSQL

> Usa esta guía cuando te entreguen un proyecto Spring Boot y debas contenerizarlo.
> Copia los archivos exactamente, solo cambia lo que se indica con `⚠️ AJUSTAR`.

---

## PASO 0 — Antes de empezar (verificaciones)

```powershell
# Verificar que Docker esté corriendo
docker version

# Ver tu usuario de Docker Hub (ya debes estar logueado)
docker info | findstr Username

# Si no estás logueado
docker login
```

---

## PASO 1 — Revisar el proyecto recibido

Abre el `pom.xml` y busca qué base de datos usa:

- Si tiene `h2` → **debes cambiarlo a PostgreSQL** (ver Paso 2)
- Si ya tiene `postgresql` → saltar al Paso 3

Abre `application.properties` y verifica:
- `server.port` → anota el puerto (normalmente 5000 u 8080)
- Si tiene config de H2 → **debes reemplazarla** (ver Paso 2)

---

## PASO 2 — Modificar el proyecto (H2 → PostgreSQL)

### 2a. Reemplazar dependencia en `pom.xml`

Busca este bloque y **elimínalo**:
```xml
<dependency>
    <groupId>com.h2database</groupId>
    <artifactId>h2</artifactId>
    <scope>runtime</scope>
</dependency>
```

**Reemplázalo con:**
```xml
<!-- PostgreSQL (reemplaza H2 para producción con contenedor) -->
<dependency>
    <groupId>org.postgresql</groupId>
    <artifactId>postgresql</artifactId>
    <scope>runtime</scope>
</dependency>
```

### 2b. Reemplazar `src/main/resources/application.properties` completo

```properties
server.port=5000

# ⚠️ AJUSTAR: cambia 5000 si el proyecto usa otro puerto

spring.datasource.url=${SPRING_DATASOURCE_URL:jdbc:postgresql://localhost:5432/inventario}
spring.datasource.username=${SPRING_DATASOURCE_USERNAME:inventario_user}
spring.datasource.password=${SPRING_DATASOURCE_PASSWORD:inventario_pass}
spring.datasource.driver-class-name=org.postgresql.Driver

spring.jpa.hibernate.ddl-auto=update
spring.jpa.show-sql=false
spring.jpa.properties.hibernate.dialect=org.hibernate.dialect.PostgreSQLDialect

spring.jackson.serialization.write-dates-as-timestamps=false
```

> ⚠️ AJUSTAR: El nombre de la base de datos `inventario` y las credenciales deben coincidir
> con los que usarás en `docker-entrypoint.sh` más abajo.

---

## PASO 3 — Crear los archivos Docker

Crea estos 6 archivos en la **raíz del proyecto** (donde está el `pom.xml`):

---

### 📄 Archivo 1: `Dockerfile`

```dockerfile
# ==============================
# ETAPA 1: COMPILACIÓN
# ==============================
FROM maven:3.9.8-eclipse-temurin-21 AS build

WORKDIR /build

# Copiamos pom.xml primero para aprovechar la caché de Docker
COPY pom.xml .
RUN mvn dependency:go-offline -B

# Copiamos el código y compilamos
COPY src ./src
RUN mvn clean package -DskipTests -B


# ==============================
# ETAPA 2: EJECUCIÓN
# ==============================
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Instalamos Java, Nginx, PostgreSQL y Supervisor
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

# Copiamos el JAR de la etapa de compilación
COPY --from=build /build/target/*.jar /app/app.jar

# Eliminamos configuración por defecto de Nginx
RUN rm -f /etc/nginx/sites-enabled/default \
    && rm -f /etc/nginx/sites-available/default \
    && rm -f /etc/nginx/conf.d/default.conf

# Copiamos nuestra configuración
COPY nginx.conf /etc/nginx/sites-available/app.conf
RUN ln -s /etc/nginx/sites-available/app.conf /etc/nginx/sites-enabled/app.conf

COPY supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY docker-entrypoint.sh /app/docker-entrypoint.sh
COPY start-spring.sh /app/start-spring.sh

RUN chmod +x /app/docker-entrypoint.sh /app/start-spring.sh

RUN mkdir -p /var/lib/postgresql/data \
    && chown -R postgres:postgres /var/lib/postgresql

# Nginx escucha en el puerto 80 (punto de entrada externo)
EXPOSE 80

# Volumen para persistir datos de PostgreSQL
VOLUME ["/var/lib/postgresql/data"]

ENTRYPOINT ["/app/docker-entrypoint.sh"]
```

> ⚠️ AJUSTAR: Si tu app usa Java 17 en lugar de 21, cambia `openjdk-21-jre-headless` por `openjdk-17-jre-headless`
> y `eclipse-temurin-21` por `eclipse-temurin-17` en la línea FROM del build.

---

### 📄 Archivo 2: `nginx.conf`

```nginx
server {
    listen 80;
    server_name _;

    location / {
        proxy_pass http://127.0.0.1:5000;
        proxy_http_version 1.1;

        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        proxy_connect_timeout 60s;
        proxy_send_timeout    60s;
        proxy_read_timeout    60s;
    }
}
```

> ⚠️ AJUSTAR: Cambia `5000` en `proxy_pass` si tu app usa otro puerto.

---

### 📄 Archivo 3: `supervisord.conf`

```ini
[supervisord]
nodaemon=true
logfile=/dev/null
logfile_maxbytes=0

[program:postgresql]
command=/usr/lib/postgresql/16/bin/postgres -D /var/lib/postgresql/data
user=postgres
autostart=true
autorestart=true
priority=10
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0

[program:springboot]
command=/bin/bash /app/start-spring.sh
autostart=true
autorestart=true
priority=20
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0

[program:nginx]
command=/usr/sbin/nginx -g "daemon off;"
autostart=true
autorestart=true
priority=30
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
```

---

### 📄 Archivo 4: `docker-entrypoint.sh`

```bash
#!/bin/bash
set -e

echo "============================================"
echo "  Preparando base de datos PostgreSQL..."
echo "============================================"

if [ ! -s /var/lib/postgresql/data/PG_VERSION ]; then
    echo "[INFO] Primera ejecución — inicializando cluster PostgreSQL..."

    chown -R postgres:postgres /var/lib/postgresql/data
    su postgres -c "/usr/lib/postgresql/16/bin/initdb -D /var/lib/postgresql/data"

    su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data \
        -o '-c listen_addresses=localhost' \
        -w start"

    su postgres -c "psql --command=\"CREATE USER inventario_user WITH PASSWORD 'inventario_pass';\""
    su postgres -c "psql --command=\"CREATE DATABASE inventario OWNER inventario_user;\""

    echo "[INFO] Base de datos creada correctamente."

    su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data \
        -m fast -w stop"
else
    echo "[INFO] Cluster ya inicializado — omitiendo initdb."
fi

chown -R postgres:postgres /var/lib/postgresql/data

echo "[INFO] Iniciando Supervisor..."
exec /usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf
```

> ⚠️ AJUSTAR: Cambia `inventario_user`, `inventario_pass` e `inventario` (nombre de BD)
> si quieres usar credenciales distintas. Deben coincidir con `application.properties`.

---

### 📄 Archivo 5: `start-spring.sh`

```bash
#!/bin/bash
set -e

echo "[start-spring] Esperando que PostgreSQL esté listo..."

until pg_isready -h localhost -p 5432 -U inventario_user -q; do
    echo "[start-spring] PostgreSQL aún no está listo — reintentando en 2s..."
    sleep 2
done

echo "[start-spring] PostgreSQL listo. Iniciando Spring Boot..."
exec java -jar /app/app.jar
```

> ⚠️ AJUSTAR: Cambia `inventario_user` si usaste otro nombre de usuario.

---

### 📄 Archivo 6: `.dockerignore`

```
target/
.DS_Store
.git
.gitignore
.idea/
*.iml
.vscode/
*.log
```

---

## PASO 4 — Verificar estructura antes del build

```powershell
tree /F
```

Debes ver en la raíz del proyecto:
```
├── Dockerfile
├── nginx.conf
├── supervisord.conf
├── docker-entrypoint.sh
├── start-spring.sh
├── .dockerignore
├── pom.xml
└── src/
```

> 📸 **CAPTURA 1** aquí — estructura completa del proyecto

Muestra el contenido de cada archivo:
```powershell
Get-Content Dockerfile
Get-Content nginx.conf
Get-Content supervisord.conf
Get-Content docker-entrypoint.sh
Get-Content start-spring.sh
Get-Content .dockerignore
Get-Content src\main\resources\application.properties
Get-Content pom.xml
```

> 📸 **CAPTURA 2** aquí — contenido de cada archivo

---

## PASO 5 — Build de la imagen

```powershell
# ⚠️ AJUSTAR: reemplaza TUUSUARIO con tu usuario de Docker Hub
docker build -t TUUSUARIO/inventario-api:1.0 .
```

Espera varios minutos. Al final debe aparecer:
```
=> naming to docker.io/TUUSUARIO/inventario-api:1.0
```

> 📸 **CAPTURA 3** aquí — build completo desde inicio hasta mensaje de éxito

---

## PASO 6 — Push a Docker Hub

```powershell
docker login
docker push TUUSUARIO/inventario-api:1.0
```

> 📸 **CAPTURA 4** aquí — push completado con todas las capas subidas

Abre el navegador en: `https://hub.docker.com/r/TUUSUARIO/inventario-api`

> 📸 **CAPTURA 5** aquí — repositorio visible en Docker Hub

---

## PASO 7 — Verificación funcional (como tercero)

### Eliminar imagen local y hacer pull

```powershell
docker rmi TUUSUARIO/inventario-api:1.0
docker pull TUUSUARIO/inventario-api:1.0
```

### Ejecutar el contenedor

```powershell
docker run -d --name inventario -p 80:80 -v inventario_data:/var/lib/postgresql/data TUUSUARIO/inventario-api:1.0
```

Espera **20-30 segundos** y revisa los logs:
```powershell
docker logs inventario
```

Debes ver: `database system is ready to accept connections` y `PostgreSQL listo. Iniciando Spring Boot...`

---

### Captura 6 — Nginx redirige correctamente

```powershell
curl.exe http://localhost/health
```

✅ Respuesta esperada: `{"status":"ok","servicio":"inventario-api"}`  
✅ En los headers debe aparecer: `Server: nginx/...`

> 📸 **CAPTURA 6** aquí

---

### Captura 7 — Spring Boot opera sobre la base de datos

```powershell
# Crear producto
Invoke-RestMethod -Method POST -Uri http://localhost/productos -ContentType "application/json" -Body '{"nombre":"Laptop","precio":999.99,"stock":10}'

# Listar productos
curl.exe http://localhost/productos
```

✅ Respuesta esperada: `[{"id":1,"nombre":"Laptop","precio":999.99,"stock":10,"creado":"..."}]`

> 📸 **CAPTURA 7** aquí

---

### Captura 8 — Persistencia tras reinicio

```powershell
# Crear un producto si no existe
Invoke-RestMethod -Method POST -Uri http://localhost/productos -ContentType "application/json" -Body '{"nombre":"Monitor","precio":350.00,"stock":5}'

# Detener el contenedor
docker stop inventario

# Volver a iniciarlo
docker start inventario
```

Espera 20 segundos y verifica:
```powershell
curl.exe http://localhost/productos
```

✅ El Monitor debe seguir apareciendo con los mismos datos.

> 📸 **CAPTURA 8** aquí

---

### Captura 9 — PUT y DELETE funcionan

```powershell
# Actualizar
Invoke-RestMethod -Method PUT -Uri http://localhost/productos/1 -ContentType "application/json" -Body '{"nombre":"Laptop Pro","precio":1299.99,"stock":5}'

# Eliminar
Invoke-RestMethod -Method DELETE -Uri http://localhost/productos/1

# Verificar lista vacía
curl.exe http://localhost/productos
```

✅ GET final devuelve `[]`

> 📸 **CAPTURA 9** aquí

---

## PASO 8 — Comandos de análisis (última sección del examen)

```powershell
docker run -d --name web1 nginx
docker run -d --name web2 -p 8080:80 nginx
docker run -d --name web3 -p 8080:80 nginx
docker ps
docker stop web1
docker ps -a
docker rm web2
```

> ⚠️ `web3` **va a fallar** — eso es correcto y esperado (puerto 8080 ya ocupado por web2).

---

## 🚨 SOLUCIÓN DE PROBLEMAS COMUNES

### ❌ Error: `port is already allocated` al hacer `docker run`

```powershell
# Ver qué está usando el puerto 80
netstat -ano | findstr :80

# O usar otro puerto
docker run -d --name inventario -p 8080:80 -v inventario_data:/var/lib/postgresql/data TUUSUARIO/inventario-api:1.0
# Luego acceder en http://localhost:8080
```

---

### ❌ Error: `The container name "/inventario" is already in use`

```powershell
# Eliminar el contenedor anterior
docker rm -f inventario

# Volver a ejecutar
docker run -d --name inventario -p 80:80 -v inventario_data:/var/lib/postgresql/data TUUSUARIO/inventario-api:1.0
```

---

### ❌ Error 502 Bad Gateway al hacer curl

Spring Boot todavía está arrancando. Espera 20-30 segundos y vuelve a intentar.

```powershell
# Ver si Spring Boot ya arrancó
docker logs inventario

# Buscar esta línea en los logs:
# "Started InventarioApplication in X.XXX seconds"
```

---

### ❌ Error 400 Bad Request al hacer POST con curl.exe

No uses comillas escapadas con curl.exe en PowerShell. Usa `Invoke-RestMethod`:

```powershell
Invoke-RestMethod -Method POST -Uri http://localhost/productos -ContentType "application/json" -Body '{"nombre":"Laptop","precio":999.99,"stock":10}'
```

---

### ❌ Error en el build: `No compiler is provided in this environment`

El `pom.xml` necesita JDK pero el contenedor de Maven no lo encuentra. Verifica que la imagen base del build sea `maven:3.9.8-eclipse-temurin-21` (no alpine ni slim).

---

### ❌ El build falla en `mvn clean package`: error de conexión a base de datos

Asegúrate de que el build use `-DskipTests`. Los tests intentan conectarse a PostgreSQL que no existe en tiempo de build.

```dockerfile
RUN mvn clean package -DskipTests -B
```

---

### ❌ Error: `cannot remove a running container`

```powershell
# Opción 1: detener primero
docker stop NOMBRE && docker rm NOMBRE

# Opción 2: forzar
docker rm -f NOMBRE
```

---

### 🧹 Limpiar TODO para empezar desde cero

```powershell
# Detener y eliminar todos los contenedores
docker rm -f $(docker ps -aq)

# Eliminar el volumen de datos
docker volume rm inventario_data

# Eliminar la imagen local
docker rmi TUUSUARIO/inventario-api:1.0

# Verificar que todo está limpio
docker ps -a
docker volume ls
docker images
```

---

## 📋 RESUMEN RÁPIDO — Flujo completo en orden

```
1.  Revisar pom.xml → cambiar H2 por PostgreSQL
2.  Actualizar application.properties → config PostgreSQL
3.  Crear: Dockerfile, nginx.conf, supervisord.conf,
           docker-entrypoint.sh, start-spring.sh, .dockerignore
4.  tree /F  →  CAPTURA 1
5.  Get-Content de cada archivo  →  CAPTURA 2
6.  docker build -t USUARIO/imagen:1.0 .  →  CAPTURA 3
7.  docker login && docker push  →  CAPTURA 4
8.  Abrir hub.docker.com  →  CAPTURA 5
9.  docker rmi + docker pull + docker run (con volumen)
10. curl.exe /health  →  CAPTURA 6
11. POST + GET /productos  →  CAPTURA 7
12. stop + start + GET  →  CAPTURA 8
13. PUT + DELETE + GET  →  CAPTURA 9
14. web1 / web2 / web3 / ps / stop / ps -a / rm  →  última sección
```
