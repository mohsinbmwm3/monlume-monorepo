import type { APIGatewayProxyEventV2, APIGatewayProxyStructuredResultV2 } from 'aws-lambda';
import { z } from 'zod';
import { SECURITY_HEADERS } from '../security/headers.js';
import { ApiError, Errors } from './errors.js';

export interface ParsedRequest {
  query: Record<string, string>;
  body: unknown;
}

export function jsonResponse(status: number, body: unknown, requestId: string): APIGatewayProxyStructuredResultV2 {
  return {
    statusCode: status,
    headers: { ...SECURITY_HEADERS, 'x-request-id': requestId },
    body: JSON.stringify(body),
  };
}

export function errorResponse(err: ApiError, requestId: string): APIGatewayProxyStructuredResultV2 {
  return jsonResponse(err.status, { error: { code: err.code, message: err.message, requestId, ...(err.extra ?? {}) } }, requestId);
}

export function readBody(event: APIGatewayProxyEventV2, maxBytes: number, required: boolean): unknown {
  const raw = event.body;
  if (raw === undefined || raw === null || raw === '') {
    if (required) throw Errors.badRequest('Request body required');
    return undefined;
  }
  const buf = event.isBase64Encoded ? Buffer.from(raw, 'base64') : Buffer.from(raw, 'utf8');
  if (buf.length > maxBytes) throw new ApiError(413, 'PAYLOAD_TOO_LARGE', 'Request body too large');
  const ct = Object.entries(event.headers ?? {}).find(([k]) => k.toLowerCase() === 'content-type')?.[1];
  if (!ct || !/^application\/json(\s*;.*)?$/i.test(ct.trim())) {
    throw new ApiError(415, 'UNSUPPORTED_MEDIA_TYPE', 'Content-Type must be application/json');
  }
  try {
    return JSON.parse(buf.toString('utf8'));
  } catch {
    throw Errors.badRequest('Malformed JSON');
  }
}

export function parseWith<S extends z.ZodType>(schema: S, value: unknown): z.infer<S> {
  const r = schema.safeParse(value);
  if (!r.success) throw Errors.validation(r.error.issues.slice(0, 20).map((i) => ({ path: i.path.join('.'), code: i.code })));
  return r.data;
}
