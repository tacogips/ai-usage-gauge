# Darwin sampler

The sampler owns one Mach host send right until `sampler_destroy`, which is idempotent. Each successful CPU call releases its kernel buffer immediately after copying or rejecting it. No buffer is retained. The caller runs sampling on the main thread.

The installed SDK ABI reports `vm_statistics64` size 416 bytes, full count 104 and revision-1 count 38. The 152-byte revision-1 prefix has these offsets:

| Field | Offset |
| --- | ---: |
| free_count | 0 |
| active_count | 4 |
| wire_count | 12 |
| zero_fill_count | 16 |
| purgeable_count | 88 |
| compressor_page_count | 128 |
| external_page_count | 136 |
| internal_page_count | 140 |
| total_uncompressed_pages_in_compressor | 144 |

The VM buffer receives at most 38 words. Decoding requires success and 36 <= n <= 38. CPU, VM, memsize and swap failures independently clear their own flags; all four are attempted and the first error is returned. Clock failure prevents all sampling. Swap absence is distinct from a valid zero swap size. The ABI prefix and foreign declarations are file-private; the decode test resides in the same file under ODIN_TEST.
