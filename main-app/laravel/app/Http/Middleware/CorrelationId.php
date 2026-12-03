<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Str;
use Symfony\Component\HttpFoundation\Response;

class CorrelationId
{
    public function handle(Request $request, Closure $next): Response
    {
        $providedId = $request->header('X-Correlation-ID');

        // Accept only valid UUIDs to prevent arbitrary header values
        // from entering the logs.
        $correlationId = is_string($providedId) && Str::isUuid($providedId)
            ? strtolower($providedId)
            : (string) Str::uuid();

        // Make the ID available to other services during this request.
        $request->attributes->set('correlation_id', $correlationId);

        // Automatically attach the ID to Laravel log entries.
        Log::withContext([
            'correlation_id' => $correlationId,
        ]);

        try {
            if ($this->isCheckoutRequest($request)) {
                Log::channel('checkout')->info('checkout.request_started', [
                    'correlation_id' => $correlationId,
                    'method' => $request->method(),
                    'path' => '/'.$request->decodedPath(),
                ]);
            }

            $response = $next($request);

            // Return the ID to the client.
            $response->headers->set('X-Correlation-ID', $correlationId);

            return $response;
        } finally {
            // Prevent context from leaking into another request.
            Log::withoutContext();
        }
    }

    public function terminate(Request $request, Response $response): void
    {
        $correlationId = $request->attributes->get('correlation_id');

        if (! $this->isCheckoutRequest($request) || ! is_string($correlationId)) {
            return;
        }

        Log::channel('checkout')->info('checkout.request_completed', [
            'correlation_id' => $correlationId,
            'method' => $request->method(),
            'path' => '/'.$request->decodedPath(),
            'status' => $response->getStatusCode(),
        ]);
    }

    private function isCheckoutRequest(Request $request): bool
    {
        return $request->isMethod('POST')
            && $request->is('api/v1/orders', 'api/browser/orders');
    }
}
