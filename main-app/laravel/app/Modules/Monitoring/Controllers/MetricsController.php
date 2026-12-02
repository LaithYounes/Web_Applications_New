<?php

namespace App\Modules\Monitoring\Controllers;

use App\Modules\Monitoring\Services\PrometheusMetrics;
use Illuminate\Http\Response;
use Prometheus\RenderTextFormat;

class MetricsController
{
    public function __invoke(PrometheusMetrics $metrics): Response
    {
        $registry = $metrics->registry();

        $renderer = new RenderTextFormat();

        $result = $renderer->render(
            $registry->getMetricFamilySamples()
        );

        return response($result, 200, [
            'Content-Type' => RenderTextFormat::MIME_TYPE,
            'Cache-Control' => 'no-store, no-cache, must-revalidate',
        ]);
    }
}
