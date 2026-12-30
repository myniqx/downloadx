export interface HlsStream {
  bandwidth: number;
  resolution: string | null;
  codecs: string | null;
  uri: string;
}

export interface HlsMasterPlaylist {
  /** Sorted by bandwidth descending — [0] is the best quality. */
  streams: HlsStream[];
}

export interface HlsByteRange {
  offset: number;
  length: number;
}

export interface HlsInitSection {
  uri: string;
  byteRange: HlsByteRange | null;
}

export interface HlsSegment {
  uri: string;
  durationSec: number;
  byteRange: HlsByteRange | null;
  /** Initialization section (#EXT-X-MAP) this segment depends on. */
  map?: HlsInitSection | null;
}

export interface HlsMediaPlaylist {
  segments: HlsSegment[];
  totalDurationSec: number;
  targetDuration: number;
  /** True when #EXT-X-ENDLIST is absent — live stream, not supported. */
  isLive: boolean;
  /** METHOD of the first #EXT-X-KEY that encrypts segments, if any. */
  encryption?: string | null;
}
