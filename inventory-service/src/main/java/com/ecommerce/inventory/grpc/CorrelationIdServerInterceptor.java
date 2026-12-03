package com.ecommerce.inventory.grpc;

import io.grpc.Context;
import io.grpc.Contexts;
import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.grpc.server.GlobalServerInterceptor;

import java.util.UUID;

@Component
@GlobalServerInterceptor
public class CorrelationIdServerInterceptor implements ServerInterceptor {

    private static final Logger log =
            LoggerFactory.getLogger(CorrelationIdServerInterceptor.class);

    public static final Context.Key<String> CORRELATION_ID =
            Context.key("correlation-id");

    private static final Metadata.Key<String> CORRELATION_HEADER =
            Metadata.Key.of(
                    "x-correlation-id",
                    Metadata.ASCII_STRING_MARSHALLER
            );

    @Override
    public <ReqT, RespT> ServerCall.Listener<ReqT> interceptCall(
            ServerCall<ReqT, RespT> call,
            Metadata headers,
            ServerCallHandler<ReqT, RespT> next
    ) {
        String correlationId = headers.get(CORRELATION_HEADER);

        if (!isValidUuid(correlationId)) {
            correlationId = UUID.randomUUID().toString();
        }

        log.atInfo()
                .addKeyValue("rpc_method", call.getMethodDescriptor().getFullMethodName())
                .addKeyValue("correlation_id", correlationId)
                .log("Received gRPC request");

        Context context = Context.current()
                .withValue(CORRELATION_ID, correlationId);

        return Contexts.interceptCall(context, call, headers, next);
    }

    private boolean isValidUuid(String value) {
        if (value == null) {
            return false;
        }

        try {
            return UUID.fromString(value).toString()
                    .equalsIgnoreCase(value);
        } catch (IllegalArgumentException exception) {
            return false;
        }
    }
}
