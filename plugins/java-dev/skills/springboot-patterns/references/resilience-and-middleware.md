# Middleware, Retries, and Rate Limiting

Reference details for `springboot-patterns`. Load this file when implementing request filters, retry logic, or rate limiting.

## Middleware / Filters

```java
@Component
public class RequestLoggingFilter extends OncePerRequestFilter {
  private static final Logger log = LoggerFactory.getLogger(RequestLoggingFilter.class);

  @Override
  protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response,
      FilterChain filterChain) throws ServletException, IOException {
    long start = System.currentTimeMillis();
    try {
      filterChain.doFilter(request, response);
    } finally {
      long duration = System.currentTimeMillis() - start;
      log.info("req method={} uri={} status={} durationMs={}",
          request.getMethod(), request.getRequestURI(), response.getStatus(), duration);
    }
  }
}
```

## Error-Resilient External Calls

```java
public <T> T withRetry(Supplier<T> supplier, int maxAttempts) {
  int attempts = 0;
  while (true) {
    try {
      return supplier.get();
    } catch (Exception ex) {
      attempts++;
      if (attempts >= maxAttempts) {
        throw ex;
      }
      try {
        Thread.sleep((long) Math.pow(2, attempts) * 100L);
      } catch (InterruptedException ie) {
        Thread.currentThread().interrupt();
        throw ex;
      }
    }
  }
}
```

## Rate Limiting (Filter + Bucket4j)

**Security Note**: The `X-Forwarded-For` header is untrusted by default because clients can spoof it.
Only use forwarded headers when:
1. Your app is behind a trusted reverse proxy (nginx, AWS ALB, etc.)
2. You have configured `server.request.header.forwarded.strategy=web-server` or `framework` in application properties
   (Spring Boot 4.1 and earlier: `server.forward-headers-strategy=native` or `framework`, deprecated since 4.2)
3. Your proxy is configured to overwrite (not append to) the `X-Forwarded-For` header, or you use `web-server` with Tomcat (see below)

`framework` takes the first address in the header, which the client can set when the proxy appends.
If the proxy cannot overwrite the header (AWS ALB appends by default), use `web-server` with Tomcat,
which reads the addresses from the right and skips the trusted proxies.

With `framework`, Spring Boot registers `ForwardedHeaderFilter` itself, so do not declare it as a bean.
With `web-server`, the embedded server processes the headers and the filter is not used.

When one of these strategies is configured, `request.getRemoteAddr()` will automatically
return the correct client IP from the forwarded headers. Without this configuration, use
`request.getRemoteAddr()` directly - it returns the immediate connection IP, which is the only
trustworthy value.

The example needs Bucket4j 8.5 or later (`com.bucket4j:bucket4j_jdk17-core`; up to 8.10 the artifact is `bucket4j-core`)
and Caffeine (`com.github.ben-manes.caffeine:caffeine`). `Bandwidth.classic` and `Refill` are the older, deprecated form.
The buckets live in the memory of one application instance, so with several instances each one applies the limit separately.

```java
@Component
public class RateLimitFilter extends OncePerRequestFilter {
  // Bounded: a bucket that was idle for one minute is full again, so it can be dropped
  private final Cache<String, Bucket> buckets = Caffeine.newBuilder()
      .maximumSize(100_000)
      .expireAfterAccess(Duration.ofMinutes(1))
      .build();

  /*
   * SECURITY: This filter uses request.getRemoteAddr() to identify clients for rate limiting.
   *
   * If your application is behind a reverse proxy (nginx, AWS ALB, etc.), you MUST configure
   * Spring to handle forwarded headers properly for accurate client IP detection:
   *
   * 1. Set server.request.header.forwarded.strategy=web-server or framework in
   *    application.properties/yaml (Spring Boot 4.1 and earlier:
   *    server.forward-headers-strategy=native or framework)
   * 2. Ensure your proxy overwrites (not appends) the X-Forwarded-For header to prevent spoofing,
   *    or use the web-server strategy with Tomcat if the proxy can only append
   * 3. If using the web-server strategy with Tomcat and the proxy has a public address, set
   *    server.tomcat.remoteip.internal-proxies to a pattern that matches it (the default matches
   *    the private ranges)
   *
   * Without this configuration, request.getRemoteAddr() returns the proxy IP, not the client IP.
   * Do NOT read X-Forwarded-For directly - it is trivially spoofable without trusted proxy handling.
   */
  @Override
  protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response,
      FilterChain filterChain) throws ServletException, IOException {
    // Use getRemoteAddr() which returns the correct client IP when a forwarded header strategy
    // is configured, or the direct connection IP otherwise. Never trust X-Forwarded-For
    // headers directly without proper proxy configuration.
    String clientIp = request.getRemoteAddr();

    Bucket bucket = buckets.get(clientIp,
        k -> Bucket.builder()
            .addLimit(limit -> limit.capacity(100).refillGreedy(100, Duration.ofMinutes(1)))
            .build());

    ConsumptionProbe probe = bucket.tryConsumeAndReturnRemaining(1);
    if (probe.isConsumed()) {
      filterChain.doFilter(request, response);
    } else {
      long retryAfterSeconds = TimeUnit.NANOSECONDS.toSeconds(probe.getNanosToWaitForRefill()) + 1;
      response.setStatus(HttpStatus.TOO_MANY_REQUESTS.value());
      response.setHeader(HttpHeaders.RETRY_AFTER, Long.toString(retryAfterSeconds));
      response.setContentType(MediaType.APPLICATION_PROBLEM_JSON_VALUE);
      response.getWriter().write("""
          {"type":"about:blank","title":"Too Many Requests","status":429}""");
    }
  }
}
```
