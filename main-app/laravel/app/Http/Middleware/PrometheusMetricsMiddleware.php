<?php

namespace App\Http\Middleware;

use App\Modules\Monitoring\Services\PrometheusMetrics;
use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;
use Throwable;

class PrometheusMetricsMiddleware
{
    public function __construct(
        private readonly PrometheusMetrics $metrics
    ) {
    }

    public function handle(Request $request, Closure $next): Response
    {
        if ($request->is('api/metrics')) {
    return $next($request);
}

        $startedAt = microtime(true);

        try {
            $response = $next($request);

            return $response;
        } finally {
            $duration = microtime(true) - $startedAt;
            $status = isset($response)
                ? $response->getStatusCode()
                : 500;

            $route = $request->route();

            $routeName = $route
                ? ($route->getName() ?: $route->uri())
                : 'unmatched';

            // Avoid exposing dynamic identifiers as metric labels.
            $routeName = preg_replace('/\{[^}]+\}/', '*', $routeName);

            $registry = $this->metrics->registry();

            $requests = $registry->getOrRegisterCounter(
                'laravel',
                'http_requests_total',
                'Total number of HTTP requests.',
                ['method', 'route', 'status']
            );

            $requests->inc([
                $request->method(),
                $routeName,
                (string) $status,
            ]);

            $latency = $registry->getOrRegisterHistogram(
                'laravel',
                'http_request_duration_seconds',
                'HTTP request duration in seconds.',
                ['method', 'route']
            );

            $latency->observe($duration, [
                $request->method(),
                $routeName,
            ]);

            if ($status >= 400 && $status < 600) {
    $errors = $registry->getOrRegisterCounter(
        'laravel',
        'http_errors_total',
        'Total number of HTTP error responses (4xx and 5xx).',
        ['method', 'route', 'status']
    );

    $errors->inc([
        $request->method(),
        $routeName,
        (string) $status,
    ]);
}
        }
    }
}
