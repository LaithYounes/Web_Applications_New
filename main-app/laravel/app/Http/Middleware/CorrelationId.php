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
            $response = $next($request);

            // Return the ID to the client.
            $response->headers->set('X-Correlation-ID', $correlationId);

            return $response;
        } finally {
            // Prevent context from leaking into another request.
            Log::withoutContext();
        }
    }
}
