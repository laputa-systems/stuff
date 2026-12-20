/** Interval-frame aggregation and canonical encoding shared by the producer. */
export declare const FRAME_MINUTE_MS = 60000;
export declare const FRAME_IDLE_MS: number;
export declare const MAX_FRAME_SERIES = 32;
export declare const MAX_FRAME_SERIES_BYTES: number;
export declare const MAX_HISTOGRAM_BUCKET = 103;
export declare const FRAME_QUEUE_LIMIT = 15;
export declare const SUCCESS_OUTCOME = "ok";
export interface FrameTotals {
    recorded: number;
    failed: number;
    invalid: number;
    sampledOut: number;
    eventsDropped: number;
}
export interface FrameSeriesAccumulator {
    readonly release: string;
    readonly operation: string;
    readonly outcome: string;
    readonly errorCode: string | undefined;
    count: number;
    kept: number;
    durationMsSum: number;
    durationMsMax: number;
    readonly buckets: Map<number, number>;
    readonly work: Map<string, {
        present: number;
        total: number;
    }>;
}
export interface FrameSeriesPlain {
    readonly release: string;
    readonly operation: string;
    readonly outcome: string;
    readonly errorCode?: string;
    readonly count: number;
    readonly kept: number;
    readonly durationMsSum: number;
    readonly durationMsMax: number;
    readonly buckets: readonly (readonly [number, number])[];
    readonly work: Readonly<Record<string, readonly [number, number]>>;
}
export interface IntervalFramePlain {
    readonly schemaVersion: 1;
    readonly producer: {
        readonly id: string;
        readonly startedAtMs: number;
    };
    readonly sequence: number;
    readonly fromMs: number;
    readonly toMs: number;
    readonly final: boolean;
    readonly totals: FrameTotals;
    readonly series: readonly FrameSeriesPlain[];
    readonly overflow: {
        readonly series: number;
        readonly count: number;
        readonly failed: number;
    };
}
/** `log4/1`: exact integer milliseconds below 8, then four equal buckets per power of two. */
export declare function histogramBucket(ms: number): number;
export declare function seriesKeyOf(release: string, operation: string, outcome: string, errorCode: string | undefined): string;
export declare function compareSeriesFields(left: {
    release: string;
    operation: string;
    outcome: string;
    errorCode: string | undefined;
}, right: {
    release: string;
    operation: string;
    outcome: string;
    errorCode: string | undefined;
}): number;
export declare function accumulateSeries(series: Map<string, FrameSeriesAccumulator>, fields: {
    release: string;
    operation: string;
    outcome: string;
    errorCode: string | undefined;
}, durationMs: number, work: Readonly<Record<string, number>>): FrameSeriesAccumulator;
export declare function buildIntervalFrame(options: {
    readonly producer: {
        readonly id: string;
        readonly startedAtMs: number;
    };
    readonly sequence: number;
    readonly fromMs: number;
    readonly toMs: number;
    readonly final: boolean;
    readonly totals: FrameTotals;
    readonly series: ReadonlyMap<string, FrameSeriesAccumulator>;
}): IntervalFramePlain;
export declare function encodeIntervalFrame(frame: IntervalFramePlain): string;
