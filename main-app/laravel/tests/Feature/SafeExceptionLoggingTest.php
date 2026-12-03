<?php

namespace Tests\Feature;

use App\Models\User;
use App\Modules\Orders\Models\Order;
use App\Modules\Orders\Services\OrderService;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\Artisan;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Str;
use Mockery\MockInterface;
use RuntimeException;
use Symfony\Component\Console\Command\Command;
use Tests\TestCase;

class SafeExceptionLoggingTest extends TestCase
{
    private array $logPaths = [];

    protected function setUp(): void
    {
        parent::setUp();

        config(['logging.default' => 'single']);
        foreach (['single', 'checkout', 'application_exceptions'] as $channel) {
            $this->logPaths[$channel] = tempnam(sys_get_temp_dir(), "observability-{$channel}-");
            config(["logging.channels.{$channel}.path" => $this->logPaths[$channel]]);
            Log::forgetChannel($channel);
        }
    }

    protected function tearDown(): void
    {
        foreach ($this->logPaths as $channel => $path) {
            Log::forgetChannel($channel);
            unlink($path);
        }

        parent::tearDown();
    }

    public function test_checkout_failure_logs_safe_context_once_with_the_request_correlation_id(): void
    {
        $exception = $this->queryException();
        $correlationId = (string) Str::uuid();
        $this->mock(OrderService::class, function (MockInterface $mock) use ($exception): void {
            $mock->shouldReceive('createOrder')->once()->andThrow($exception);
        });

        $this->actingAs(User::factory()->make(['role' => 'customer']), 'api')
            ->postJson('/api/v1/orders?probe=fixture-query-secret', ['password' => 'fixture-body-secret'], [
                'X-Correlation-ID' => $correlationId,
                'X-Private' => 'fixture-header-secret',
            ])
            ->assertStatus(500)
            ->assertHeader('X-Correlation-ID', $correlationId)
            ->assertExactJson([
                'success' => false,
                'message' => 'An unexpected server error occurred.',
                'data' => null,
                'errors' => null,
            ]);

        $records = $this->readSafeRecords('checkout');
        $exceptions = $this->readSafeRecords('application_exceptions');
        $this->assertSame(
            ['checkout.request_started', 'checkout.request_completed'],
            array_column($records, 'message'),
        );
        $this->assertSame(['application.exception'], array_column($exceptions, 'message'));
        foreach (array_merge($records, $exceptions) as $record) {
            $this->assertSame($correlationId, $record['context']['correlation_id']);
        }

        $this->assertEquals([
            'exception_type' => QueryException::class,
            'file' => basename(__FILE__),
            'line' => $exception->getLine(),
            'route' => 'api/v1/orders',
            'correlation_id' => $correlationId,
        ], $exceptions[0]['context']);
        $this->assertSame(500, $records[1]['context']['status']);
        $this->assertSame([], $this->readSafeRecords('single'));
    }

    public function test_successful_and_unauthenticated_checkouts_use_the_dedicated_file(): void
    {
        $successId = (string) Str::uuid();
        $rejectedId = (string) Str::uuid();
        $order = (new Order(['total_amount' => '19.00']))->setRelation('items', collect());
        $this->mock(OrderService::class, function (MockInterface $mock) use ($order): void {
            $mock->shouldReceive('createOrder')->once()->andReturn($order);
        });

        $this->postJson('/api/v1/orders', [], ['X-Correlation-ID' => $rejectedId])
            ->assertUnauthorized()
            ->assertHeader('X-Correlation-ID', $rejectedId);
        $this->actingAs(User::factory()->make(['role' => 'customer']), 'api')
            ->postJson('/api/v1/orders', [], ['X-Correlation-ID' => $successId])
            ->assertCreated()
            ->assertHeader('X-Correlation-ID', $successId);

        $records = $this->readSafeRecords('checkout');
        $this->assertSame([
            'checkout.request_started', 'checkout.request_completed',
            'checkout.request_started', 'checkout.request_completed',
        ], array_column($records, 'message'));
        $this->assertSame(
            [$rejectedId, $rejectedId, $successId, $successId],
            array_column(array_column($records, 'context'), 'correlation_id'),
        );
        $this->assertSame(401, $records[1]['context']['status']);
        $this->assertSame(201, $records[3]['context']['status']);
        $this->assertSame([], $this->readSafeRecords('application_exceptions'));
        $this->assertSame([], $this->readSafeRecords('single'));
    }

    public function test_email_publisher_failure_uses_safe_json_and_console_output(): void
    {
        $exception = $this->queryException();
        DB::shouldReceive('connection')->once()->andThrow($exception);

        $this->assertSame(Command::FAILURE, Artisan::call('orders:publish-emails'));
        $output = Artisan::output();
        $this->assertStringContainsString('Order email publishing stopped due to an internal error.', $output);
        $this->assertNoSecrets($output);

        $records = $this->readSafeRecords('application_exceptions');
        $this->assertSame(['application.exception'], array_column($records, 'message'));
        $this->assertEquals([
            'exception_type' => QueryException::class,
            'file' => basename(__FILE__),
            'line' => $exception->getLine(),
            'operation' => 'orders:publish-emails',
        ], $records[0]['context']);
        $this->assertSame([], $this->readSafeRecords('checkout'));
        $this->assertSame([], $this->readSafeRecords('single'));
    }

    private function queryException(): QueryException
    {
        return new QueryException(
            'sqlite',
            'select * from fixture_accounts where private_value = ?',
            ['fixture-binding-secret'],
            new RuntimeException('fixture-exception-secret', 0, new RuntimeException('fixture-previous-secret')),
        );
    }

    private function readSafeRecords(string $channel): array
    {
        $path = $this->logPaths[$channel];
        $log = file_get_contents($path);
        $this->assertNoSecrets($log);

        return array_map(
            static fn (string $line): array => json_decode($line, true, flags: JSON_THROW_ON_ERROR),
            file($path, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES),
        );
    }

    private function assertNoSecrets(string $output): void
    {
        foreach ([
            'fixture_accounts',
            'fixture-binding-secret',
            'fixture-exception-secret',
            'fixture-previous-secret',
            'fixture-query-secret',
            'fixture-body-secret',
            'fixture-header-secret',
        ] as $secret) {
            $this->assertStringNotContainsString($secret, $output);
        }
    }
}

