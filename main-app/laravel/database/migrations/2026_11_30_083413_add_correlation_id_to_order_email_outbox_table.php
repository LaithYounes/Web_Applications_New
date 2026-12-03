<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        if (Schema::hasColumn('order_email_outbox', 'correlation_id')) {
            return;
        }

        Schema::table('order_email_outbox', function (Blueprint $table) {
            $table->uuid('correlation_id')->nullable();
        });
    }

    public function down(): void
    {
        Schema::table('order_email_outbox', function (Blueprint $table) {
            $table->dropColumn('correlation_id');
        });
    }
};