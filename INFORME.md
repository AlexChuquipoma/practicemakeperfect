# Informe — Contenerización de API REST de Inventario con Docker

**Nombre:** Alexander Chuquipoma  
**Carrera:** Ingeniería en Sistemas / Computación Distribuida  
**Fecha:** 31 de mayo de 2026  
**Imagen publicada:** `alexanderchuquipoma/inventario-api:1.0`

---

## Tabla de Contenidos

1. [Descripción del proyecto](#1-descripción-del-proyecto)
2. [Parte 1 — Diseño y construcción de la imagen](#2-parte-1--diseño-y-construcción-de-la-imagen)
3. [Parte 2 — Proceso de build](#3-parte-2--proceso-de-build)
4. [Parte 3 — Publicación en Docker Hub](#4-parte-3--publicación-en-docker-hub)
5. [Parte 4 — Verificación funcional](#5-parte-4--verificación-funcional)
6. [Análisis de comandos Docker](#6-análisis-de-comandos-docker)
7. [Conclusión](#7-conclusión)

---

## 1. Descripción del proyecto

Se recibió el código fuente de una API REST construida con **Spring Boot 3.3.2 (Java 21)** que implementa un CRUD completo de productos con persistencia en base de datos. El objetivo fue contenerizar la aplicación en una **única imagen Docker** que ejecute simultáneamente:

- Un **servidor web Nginx** como punto de entrada (proxy inverso)
- La **aplicación Spring Boot** en el puerto interno 5000
- Una **base de datos PostgreSQL 16** para la persistencia

Adicionalmente, el código fuente fue modificado para migrar de **H2 embebido** a **PostgreSQL**, que es la elección correcta para un entorno de producción.

**Estructura del proyecto tras la configuración:**

```
app/
├── Dockerfile                   ← imagen multi-etapa
├── nginx.conf                   ← configuración del proxy inverso
├── supervisord.conf             ← gestor de procesos
├── docker-entrypoint.sh         ← script de inicialización
├── start-spring.sh              ← arranca Spring Boot esperando a PostgreSQL
├── .dockerignore                ← exclusiones del contexto de build
├── pom.xml                      ← dependencias Maven (modificado: H2 → PostgreSQL)
└── src/main/
    ├── resources/
    │   └── application.properties   ← configurado para PostgreSQL
    └── java/com/distribuidos/inventario/
        ├── InventarioApplication.java
        ├── model/Producto.java
        ├── repository/ProductoRepository.java
        └── controller/
            ├── ProductoController.java
            └── HealthController.java
```

> **[CAPTURA 1]** — Estructura de archivos del proyecto completa (`tree /F`)

---

## 2. Parte 1 — Diseño y construcción de la imagen

### 2.1 Archivos de configuración

#### `Dockerfile`

```dockerfile
# ==============================
# ETAPA 1: COMPILACIÓN
# ==============================
FROM maven:3.9.8-eclipse-temurin-21 AS build

WORKDIR /build

COPY pom.xml .
RUN mvn dependency:go-offline -B

COPY src ./src
RUN mvn clean package -DskipTests -B


# ==============================
# ETAPA 2: EJECUCIÓN
# ==============================
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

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

COPY --from=build /build/target/*.jar /app/inventario.jar

RUN rm -f /etc/nginx/sites-enabled/default \
    && rm -f /etc/nginx/sites-available/default \
    && rm -f /etc/nginx/conf.d/default.conf

COPY nginx.conf /etc/nginx/sites-available/inventario.conf
RUN ln -s /etc/nginx/sites-available/inventario.conf /etc/nginx/sites-enabled/inventario.conf

COPY supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY docker-entrypoint.sh /app/docker-entrypoint.sh
COPY start-spring.sh /app/start-spring.sh

RUN chmod +x /app/docker-entrypoint.sh /app/start-spring.sh

RUN mkdir -p /var/lib/postgresql/data \
    && chown -R postgres:postgres /var/lib/postgresql

EXPOSE 80

VOLUME ["/var/lib/postgresql/data"]

ENTRYPOINT ["/app/docker-entrypoint.sh"]
```

#### `nginx.conf`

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

#### `supervisord.conf`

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

#### `docker-entrypoint.sh`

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

    echo "[INFO] Base de datos 'inventario' creada correctamente."

    su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data \
        -m fast -w stop"
else
    echo "[INFO] Cluster PostgreSQL ya inicializado — omitiendo initdb."
fi

chown -R postgres:postgres /var/lib/postgresql/data

echo "[INFO] Iniciando Supervisor..."
exec /usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf
```

#### `start-spring.sh`

```bash
#!/bin/bash
set -e

echo "[start-spring] Esperando que PostgreSQL esté listo..."

until pg_isready -h localhost -p 5432 -U inventario_user -q; do
    echo "[start-spring] PostgreSQL aún no está listo — reintentando en 2s..."
    sleep 2
done

echo "[start-spring] PostgreSQL listo. Iniciando Spring Boot en el puerto 5000..."
exec java -jar /app/inventario.jar
```

#### `.dockerignore`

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

#### `application.properties` (modificado)

```properties
server.port=5000

spring.datasource.url=${SPRING_DATASOURCE_URL:jdbc:postgresql://localhost:5432/inventario}
spring.datasource.username=${SPRING_DATASOURCE_USERNAME:inventario_user}
spring.datasource.password=${SPRING_DATASOURCE_PASSWORD:inventario_pass}
spring.datasource.driver-class-name=org.postgresql.Driver

spring.jpa.hibernate.ddl-auto=update
spring.jpa.show-sql=false
spring.jpa.properties.hibernate.dialect=org.hibernate.dialect.PostgreSQLDialect

spring.jackson.serialization.write-dates-as-timestamps=false
```

> **[CAPTURA 2]** — Contenido de cada archivo de configuración mostrado en terminal

---

### 2.2 Justificaciones técnicas

#### ¿Por qué esa imagen base?

Se eligió una estrategia **multi-etapa** con dos imágenes base distintas:

- **Etapa 1 — `maven:3.9.8-eclipse-temurin-21`**: imagen oficial de Maven con JDK 21 integrado, ideal para compilar y empaquetar el proyecto Spring Boot. Su uso se limita a la etapa de build; el artefacto resultante (el JAR) es el único elemento que pasa a la siguiente etapa.

- **Etapa 2 — `ubuntu:24.04`**: distribución Linux LTS estable y con soporte de paquetes robusto. Se eligió frente a Alpine porque los paquetes de PostgreSQL, Nginx y OpenJDK están bien mantenidos en los repositorios oficiales de Ubuntu, sin necesidad de compilaciones desde fuente ni repositorios externos, lo que reduce el riesgo de incompatibilidades en producción.

#### ¿Por qué esa estrategia de build (multi-etapa)?

El build **multi-etapa** (`FROM ... AS build`) permite compilar la aplicación dentro del propio proceso de construcción de la imagen sin incluir las herramientas de compilación (Maven, JDK completo, fuentes) en la imagen final. Esto reduce drásticamente el tamaño de la imagen: Maven con sus dependencias puede superar los 500 MB, mientras que la imagen final solo necesita el JRE (runtime) junto con el JAR compilado. Además, la imagen final no expone código fuente ni herramientas de desarrollo, lo que mejora la seguridad.

#### ¿Qué gestor de procesos se usa y por qué?

Se usa **Supervisor** (`supervisord`). Docker está diseñado para ejecutar un único proceso principal (PID 1), pero este caso requiere tres servicios simultáneos: PostgreSQL, Spring Boot y Nginx. Supervisor resuelve esto siendo el PID 1 del contenedor y gestionando los tres procesos como subprocesos. Las ventajas frente a alternativas como `s6-overlay` o scripts con `&` en background son:

- **Reinicio automático** (`autorestart=true`): si cualquier servicio cae, Supervisor lo relanza.
- **Orden de arranque controlado** mediante el campo `priority` (PostgreSQL=10, Spring Boot=20, Nginx=30).
- **Logs centralizados** en stdout/stderr del contenedor, accesibles con `docker logs`.

#### ¿Qué motor de base de datos se eligió y qué implicaciones tiene?

Se eligió **PostgreSQL 16**. El proyecto original usaba H2 (base de datos embebida en memoria/archivo), que es adecuada para desarrollo pero no para producción porque no soporta conexiones concurrentes robustas ni es compatible con la mayoría de entornos de staging/producción. PostgreSQL es el motor relacional de código abierto más usado en producción, con soporte completo de transacciones ACID, índices avanzados y alta compatibilidad con Spring Data JPA / Hibernate. La implicación más relevante es que la base de datos ahora es un proceso separado dentro del contenedor, lo que requiere coordinar su arranque antes de que Spring Boot intente conectarse.

#### ¿Cómo persisten los datos si el contenedor se reinicia?

Se declara un **VOLUME** en el Dockerfile apuntando a `/var/lib/postgresql/data`, que es el directorio donde PostgreSQL almacena todos sus archivos de datos. Al ejecutar el contenedor con `-v inventario_data:/var/lib/postgresql/data`, Docker crea un volumen nombrado en el host que sobrevive a paradas, reinicios y eliminaciones del contenedor (siempre que no se elimine el volumen explícitamente con `docker volume rm`). El script `docker-entrypoint.sh` detecta si el cluster ya fue inicializado (verificando la existencia de `PG_VERSION`) y omite el `initdb` en reinicios, garantizando que los datos existentes no se sobreescriban.

---

## 3. Parte 2 — Proceso de build

### Comando ejecutado

```bash
docker build -t alexanderchuquipoma/inventario-api:1.0 .
```

El build completó en **80 segundos**, pasando por **26 pasos** (13 de build + 13 de runtime), finalizando con:

```
=> naming to docker.io/alexanderchuquipoma/inventario-api:1.0
=> unpacking to docker.io/alexanderchuquipoma/inventario-api:1.0   11.8s
```

> **[CAPTURA 3]** — Ejecución completa del build desde el inicio hasta el mensaje de éxito

---

### Pregunta escrita — Ventaja del orden de COPY en el Dockerfile

**¿Qué ventaja concreta ofrece el orden en que se copiaron los archivos? ¿Qué pasaría si lo hiciera en orden inverso?**

En el Dockerfile, se copia primero el `pom.xml` y se ejecuta `mvn dependency:go-offline` antes de copiar el código fuente en `src/`. Esto explota el sistema de **caché de capas de Docker**: cada instrucción `RUN`, `COPY` o `ADD` genera una capa inmutable. Docker reutiliza una capa cacheada si la instrucción y todos sus inputs anteriores no han cambiado.

Como las **dependencias de Maven cambian raramente** (solo cuando se modifica el `pom.xml`), pero el **código fuente cambia frecuentemente**, este orden garantiza que en la mayoría de los builds, la capa de descarga de dependencias (que tardó ~31 segundos la primera vez) aparezca como `CACHED` y se omita, reduciendo el tiempo de build a solo los ~6 segundos de compilación del código.

Si se hiciera en **orden inverso** (copiar `src/` primero), cualquier cambio mínimo en el código fuente —incluso agregar un comentario— invalidaría la caché desde esa capa en adelante, obligando a **re-descargar cientos de MB de dependencias Maven en cada build**, multiplicando los tiempos de compilación en entornos de integración continua.

---

## 4. Parte 3 — Publicación en Docker Hub

### Comandos ejecutados

```bash
docker login
docker push alexanderchuquipoma/inventario-api:1.0
```

El push subió **13 capas** al registro, finalizando con:

```
1.0: digest: sha256:d3f6f1bc762fc5d693981fcf7f30999284ab64966a3a0e176e1513a844888adb size: 856
```

La imagen es pública y descargable con:

```bash
docker pull alexanderchuquipoma/inventario-api:1.0
```

> **[CAPTURA 4]** — Push completado en terminal con todas las capas subidas

> **[CAPTURA 5]** — Repositorio visible en Docker Hub con la imagen publicada

---

### Pregunta escrita — Información necesaria en Docker Hub

**¿Qué información debería agregar en Docker Hub para que otro desarrollador pueda usar la imagen sin acceso al código fuente?**

En la descripción del repositorio de Docker Hub se debería incluir:

1. **Comando de ejecución completo** con el volumen para persistencia:
   ```bash
   docker run -d --name inventario -p 80:80 \
     -v inventario_data:/var/lib/postgresql/data \
     alexanderchuquipoma/inventario-api:1.0
   ```

2. **Endpoints disponibles** de la API:

   | Método | Ruta | Descripción |
   |--------|------|-------------|
   | GET | `/health` | Estado de la aplicación |
   | GET | `/productos` | Listar todos los productos |
   | GET | `/productos/{id}` | Obtener un producto por ID |
   | POST | `/productos` | Crear un nuevo producto |
   | PUT | `/productos/{id}` | Actualizar un producto |
   | DELETE | `/productos/{id}` | Eliminar un producto |

3. **Puerto expuesto**: `80` (Nginx, punto de entrada público). Spring Boot corre internamente en `5000`.

4. **Variables de entorno** soportadas para configuración externa:
   - `SPRING_DATASOURCE_URL` (default: `jdbc:postgresql://localhost:5432/inventario`)
   - `SPRING_DATASOURCE_USERNAME` (default: `inventario_user`)
   - `SPRING_DATASOURCE_PASSWORD` (default: `inventario_pass`)

5. **Servicios internos**: Nginx 1.24, Spring Boot 3.3.2 con Java 21, PostgreSQL 16.

6. **Persistencia**: el volumen `/var/lib/postgresql/data` debe montarse para preservar los datos entre reinicios del contenedor.

---

## 5. Parte 4 — Verificación funcional

### Descarga de la imagen como tercero

```bash
docker rmi alexanderchuquipoma/inventario-api:1.0
docker pull alexanderchuquipoma/inventario-api:1.0
docker run -d --name inventario -p 80:80 \
  -v inventario_data:/var/lib/postgresql/data \
  alexanderchuquipoma/inventario-api:1.0
```

---

### Captura 6 — El servidor web recibe y redirige peticiones correctamente

```bash
curl http://localhost/health
```

**Respuesta obtenida:**
```json
{"status":"ok","servicio":"inventario-api"}
```

**Encabezados de respuesta confirmaron:** `Server: nginx/1.24.0 (Ubuntu)` — Nginx es quien recibe la petición y la redirige a Spring Boot en el puerto 5000, demostrando que el proxy inverso funciona correctamente.

> **[CAPTURA 6]** — Comando ejecutado y respuesta 200 OK con cabecera Server: nginx

---

### Captura 7 — La aplicación responde y opera sobre la base de datos

**Crear producto:**
```powershell
Invoke-RestMethod -Method POST -Uri http://localhost/productos `
  -ContentType "application/json" `
  -Body '{"nombre":"Laptop","precio":999.99,"stock":10}'
```

**Listar productos:**
```powershell
Invoke-RestMethod -Method GET -Uri http://localhost/productos
```

**Respuesta obtenida:**
```json
[{"id":1,"nombre":"Laptop","precio":999.99,"stock":10,"creado":"2026-05-31T23:11:21.946856"}]
```

La aplicación recibió el POST, validó el cuerpo JSON, lo persistió en PostgreSQL y devolvió el objeto con el `id` generado automáticamente por la secuencia de la base de datos.

> **[CAPTURA 7]** — POST y GET con respuesta del producto creado

---

### Captura 8 — Los datos persisten tras detener y reiniciar el contenedor

```bash
Invoke-RestMethod -Method POST -Uri http://localhost/productos `
  -ContentType "application/json" `
  -Body '{"nombre":"Monitor","precio":350.00,"stock":5}'

docker stop inventario
docker start inventario
# (esperar ~20 segundos)
curl.exe http://localhost/productos
```

**Respuesta obtenida después del reinicio:** el producto "Monitor" seguía presente con el mismo `id` y datos, demostrando que el volumen `/var/lib/postgresql/data` persistió los datos del cluster de PostgreSQL entre reinicios del contenedor.

> **[CAPTURA 8]** — docker stop, docker start y GET confirmando datos persistidos

---

### Captura 9 — Operaciones PUT y DELETE funcionan correctamente

**Actualizar producto:**
```powershell
Invoke-RestMethod -Method PUT -Uri http://localhost/productos/1 `
  -ContentType "application/json" `
  -Body '{"nombre":"Laptop Pro","precio":1299.99,"stock":5}'
```

**Respuesta:**
```
id     : 1
nombre : Laptop Pro
precio : 1299,99
stock  : 5
creado : 2026-05-31T23:11:21.946856
```

**Eliminar producto:**
```powershell
Invoke-RestMethod -Method DELETE -Uri http://localhost/productos/1
```

**Respuesta:**
```
mensaje
-------
Producto 1 eliminado
```

**Verificar lista vacía:**
```powershell
Invoke-RestMethod -Method GET -Uri http://localhost/productos
# Resultado: []
```

> **[CAPTURA 9]** — PUT, DELETE y GET confirmando operación exitosa y lista vacía

---

### Pregunta escrita — Race condition entre Nginx y Spring Boot

**Si al ejecutar el contenedor la aplicación Spring Boot tarda 15 segundos en arrancar pero Nginx arranca en 1 segundo, ¿qué problema podría ocurrir y cómo lo resolvería?**

**Problema:** Nginx estaría listo en el segundo 1 y comenzaría a aceptar peticiones HTTP. Sin embargo, Spring Boot todavía no estaría escuchando en el puerto 5000. Al recibir una petición, Nginx intentaría hacer `proxy_pass` a `127.0.0.1:5000` y, al no haber ningún proceso escuchando ahí, devolvería un **error 502 Bad Gateway** al cliente. Este error se observó brevemente durante las pruebas de esta práctica.

**Soluciones implementadas y posibles:**

1. **Timeouts extendidos en nginx.conf** *(ya implementado)*: los valores `proxy_connect_timeout 60s`, `proxy_send_timeout 60s` y `proxy_read_timeout 60s` le dan a Nginx tiempo de esperar la respuesta del backend en lugar de fallar inmediatamente.

2. **Script `start-spring.sh` con `pg_isready`** *(ya implementado)*: garantiza que Spring Boot no intente conectarse a PostgreSQL antes de que esté listo, evitando otro tipo de race condition entre la BD y la aplicación.

3. **Health check en el Dockerfile** *(mejora recomendada)*:
   ```dockerfile
   HEALTHCHECK --interval=10s --timeout=5s --retries=6 \
     CMD curl -f http://localhost:5000/health || exit 1
   ```
   Esto permite que orquestadores como Kubernetes o Docker Swarm solo envíen tráfico al contenedor una vez que Spring Boot ha superado el health check.

4. **`proxy_next_upstream` en Nginx** *(mejora avanzada)*: configurar Nginx para reintentar la petición si recibe un error 502/504, dándole más oportunidades al backend de estar listo:
   ```nginx
   proxy_next_upstream error timeout http_502 http_504;
   ```

---

## 6. Análisis de comandos Docker

### Secuencia de comandos

```bash
docker run -d --name web1 nginx
docker run -d --name web2 -p 8080:80 nginx
docker run -d --name web3 -p 8080:80 nginx
docker ps
docker stop web1
docker ps -a
docker rm web2
```

### ¿Qué imprime cada paso?

| Comando | Salida esperada | Explicación |
|---------|----------------|-------------|
| `docker run -d --name web1 nginx` | ID del contenedor (hash) | Inicia web1 sin mapeo de puertos. Nginx corre pero no es accesible desde el host. |
| `docker run -d --name web2 -p 8080:80 nginx` | ID del contenedor (hash) | Inicia web2 mapeando el puerto 8080 del host al 80 del contenedor. |
| `docker run -d --name web3 -p 8080:80 nginx` | **Error**: `Bind for 0.0.0.0:8080 failed: port is already allocated` | Falla porque el puerto 8080 del host ya está en uso por web2. |
| `docker ps` | Lista web1 y web2 en estado Up | Solo muestra contenedores en ejecución. web3 no aparece porque nunca arrancó. |
| `docker stop web1` | `web1` | Detiene gracefully web1 enviando SIGTERM y esperando hasta 10 segundos. |
| `docker ps -a` | Lista web1 (Exited), web2 (Up), web3 (Created/Exited) | Muestra **todos** los contenedores, independientemente de su estado. |
| `docker rm web2` | **Error**: `cannot remove a running container` | web2 sigue en ejecución; Docker no permite borrarlo sin detenerlo primero. |

---

### ¿Cuál de los tres contenedores NO se ejecutará correctamente y por qué?

**`web3`** no se ejecutará correctamente. Al intentar mapear `-p 8080:80`, Docker intenta vincular el puerto 8080 del host a la interfaz de red. Como `web2` ya tiene ese puerto reservado, el kernel rechaza el bind con el error:

```
docker: Error response from daemon: driver failed programming external connectivity:
Bind for 0.0.0.0:8080 failed: port is already allocated.
```

`web1` sí corre correctamente (sin mapeo de puertos, es accesible solo desde dentro de la red Docker). `web2` también corre correctamente con el mapeo `8080:80`.

---

### ¿Qué diferencia hay entre `docker ps` y `docker ps -a` tras los comandos?

- **`docker ps`**: muestra únicamente los contenedores en estado **Running**. Tras los comandos, mostraría solo `web2` (web1 fue detenido, web3 nunca arrancó).

- **`docker ps -a`**: muestra **todos los contenedores** independientemente de su estado. Mostraría:
  - `web1` → estado `Exited` (fue detenido con `docker stop`)
  - `web2` → estado `Up` (en ejecución)
  - `web3` → estado `Created` o `Exited` (falló al iniciar por conflicto de puerto)

La diferencia es crítica en diagnóstico: un contenedor que falla y queda en estado `Exited` no aparece en `docker ps` pero sí en `docker ps -a`, lo que permite investigar el error con `docker logs <nombre>`.

---

### ¿Es posible borrar `web2` estando en ese estado? Argumente.

Técnicamente sí, pero **no directamente con `docker rm web2`**. En su estado actual (`Running`), Docker rechaza la eliminación para proteger procesos en ejecución, devolviendo:

```
Error response from daemon: You cannot remove a running container [...]. Stop the container before attempting removal or force remove.
```

Para eliminarlo existen dos alternativas:

1. **Detener primero, luego eliminar** (forma correcta y segura):
   ```bash
   docker stop web2 && docker rm web2
   ```
   Envía SIGTERM al proceso principal, espera el apagado graceful y luego elimina el contenedor.

2. **Forzar la eliminación** (omite el apagado graceful):
   ```bash
   docker rm -f web2
   ```
   Envía SIGKILL directamente y elimina el contenedor de inmediato, sin dar tiempo al proceso a liberar recursos. Útil en situaciones de emergencia pero puede causar corrupción de datos si el proceso estaba escribiendo en disco.

---

## 7. Conclusión

### ¿Qué cambiaría si esta imagen fuera a un entorno de producción real con múltiples instancias?

La arquitectura de **"todo en un contenedor"** implementada en esta práctica es correcta para un entorno de desarrollo o demostración, pero es incompatible con los requisitos de un entorno de producción con múltiples instancias. Los cambios necesarios serían:

1. **Separar los servicios en contenedores independientes**: cada servicio (Nginx, Spring Boot, PostgreSQL) debe ser su propio contenedor, gestionado preferiblemente con `docker-compose` en desarrollo o con **Kubernetes** en producción. Esto permite escalar solo el componente que lo necesita (por ejemplo, múltiples réplicas de Spring Boot sin duplicar la base de datos).

2. **Base de datos como servicio gestionado externo**: PostgreSQL dentro de un contenedor de aplicación no es adecuado para producción con múltiples instancias porque los datos estarían atados a un nodo específico. Se usaría un servicio gestionado como **Amazon RDS**, **Google Cloud SQL** o **Azure Database for PostgreSQL**, que ofrece alta disponibilidad, backups automáticos y réplicas de lectura.

3. **Spring Boot como servicio stateless escalable**: sin base de datos local, el contenedor de Spring Boot sería completamente stateless y podría tener N réplicas detrás de un load balancer, con autoescalado basado en CPU o métricas de peticiones.

4. **Nginx reemplazado por un Ingress Controller o Load Balancer gestionado**: en Kubernetes se usaría un **Ingress Controller** (Nginx Ingress, Traefik) o un Application Load Balancer del proveedor cloud para distribuir el tráfico entre las réplicas de Spring Boot.

5. **Secrets management**: las credenciales de la base de datos no estarían codificadas como valores por defecto en `application.properties`, sino gestionadas con **Kubernetes Secrets**, **AWS Secrets Manager** o **HashiCorp Vault**.

6. **Health checks y readiness/liveness probes**: el orquestador usaría el endpoint `/health` para saber cuándo un pod está listo para recibir tráfico (`readinessProbe`) y cuándo debe reiniciarse (`livenessProbe`).

7. **Imagen sin herramientas de diagnóstico innecesarias**: se eliminaría `curl` y otras utilidades del runtime para reducir la superficie de ataque, usando imágenes distroless o Alpine como base.

---

*Informe generado para la asignatura de Sistemas Distribuidos — Contenerización con Docker*
