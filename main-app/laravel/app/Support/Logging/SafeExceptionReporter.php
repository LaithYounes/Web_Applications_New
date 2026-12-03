<?php

namespace App\Support\Logging;

use Illuminate\Support\Facades\Log;
use Illuminate\Support\Str;
use Throwable;

class SafeExceptionReporter
{
    public function report(Throwable $exception, ?string $operation = null, ?string $correlationId = null): void
    {
        $request = app()->bound('request') ? app('request') : null;
        $context = [
            'exception_type' => $exception::class,
            'file' => basename($exception->getFile()),
            'line' => $exception->getLine(),
        ];

        if ($operation !== null) {
            $context['operation'] = $operation;
        } elseif ($route = $request?->route()) {
            $context['route'] = $route->uri();
        }

        $correlationId ??= $request?->attributes->get('correlation_id');
        if (is_string($correlationId) && Str::isUuid($correlationId)) {
            $context['correlation_id'] = $correlationId;
        }

        Log::channel('application_exceptions')->error('application.exception', $context);
    }
}
