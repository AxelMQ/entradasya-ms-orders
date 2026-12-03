# ==============================================================================
# Dockerfile: ms-orders (Java 21 Spring Boot - jlink JRE mínimo + Layered JAR)
# ==============================================================================

# Etapa 1: Compilación Maven, extracción de capas y generación de JRE mínimo
FROM maven:3.9-eclipse-temurin-21-alpine AS builder

WORKDIR /build

COPY pom.xml ./
RUN mvn dependency:go-offline -B

COPY src ./src
RUN mvn clean package -DskipTests -B && \
    java -Djarmode=tools -jar target/ms-orders-*.jar extract --layers --launcher --destination /build/extracted

# Detectar módulos JDK requeridos por las dependencias + módulos runtime (TLS/JMX/Netty)
RUN jdeps --ignore-missing-deps -q --recursive --multi-release 21 --print-module-deps \
      --class-path '/build/extracted/dependencies/BOOT-INF/lib/*' \
      /build/extracted/application/BOOT-INF/classes > /tmp/deps.info && \
    jlink \
      --add-modules "$(cat /tmp/deps.info),jdk.crypto.ec,jdk.unsupported,java.instrument,java.management,java.naming,java.sql" \
      --strip-debug \
      --no-man-pages \
      --no-header-files \
      --compress=zip-6 \
      --output /opt/jre-minimal

# Etapa 2: Imagen mínima de ejecución sobre Alpine 3.21 (sin wget redundante)
FROM alpine:3.21 AS runner

WORKDIR /app

# Solo librerías nativas mínimas para HotSpot JVM y certificados CA (BusyBox ya incluye wget)
RUN apk add --no-cache ca-certificates libstdc++ tzdata && \
    addgroup -g 10001 spring && \
    adduser -u 10001 -G spring -s /sbin/nologin -D spring

ENV JAVA_HOME=/opt/jre-minimal \
    PATH="/opt/jre-minimal/bin:$PATH" \
    SERVER_PORT=8003 \
    JAVA_OPTS="-XX:MaxRAMPercentage=75.0 -XX:InitialRAMPercentage=35.0 -XX:+UseSerialGC -Djava.security.egd=file:/dev/./urandom"

COPY --from=builder /opt/jre-minimal /opt/jre-minimal
COPY --from=builder --chown=spring:spring /build/extracted/dependencies/ ./
COPY --from=builder --chown=spring:spring /build/extracted/spring-boot-loader/ ./
COPY --from=builder --chown=spring:spring /build/extracted/snapshot-dependencies/ ./
COPY --from=builder --chown=spring:spring /build/extracted/application/ ./

USER spring

EXPOSE 8003

HEALTHCHECK --interval=20s --timeout=5s --start-period=20s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8003/actuator/health || exit 1

ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS org.springframework.boot.loader.launch.JarLauncher"]
