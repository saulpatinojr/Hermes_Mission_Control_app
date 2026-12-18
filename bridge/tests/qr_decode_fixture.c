/* Test-only adapter around the independently vendored quirc decoder.
 * Reads little-endian width and height followed by grayscale pixels on stdin.
 * Writes only decoded payload bytes to stdout; it emits no diagnostic text.
 * Succeeds only when exactly one code in the image decodes.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "quirc.h"

static int read_u32(uint32_t *value)
{
	uint8_t bytes[4];

	if (fread(bytes, 1, sizeof(bytes), stdin) != sizeof(bytes))
		return -1;
	*value = (uint32_t)bytes[0]
	       | ((uint32_t)bytes[1] << 8)
	       | ((uint32_t)bytes[2] << 16)
	       | ((uint32_t)bytes[3] << 24);
	return 0;
}

int main(void)
{
	uint32_t width;
	uint32_t height;
	struct quirc *decoder;
	uint8_t *image;
	struct quirc_code code;
	struct quirc_data data;
	struct quirc_data candidate;
	int count;
	int index;
	int decoded = 0;
	int actual_width;
	int actual_height;
	int result = 1;

	if (read_u32(&width) || read_u32(&height)
	    || width == 0 || height == 0
	    || width > 2048 || height > 2048
	    || (size_t)width > SIZE_MAX / (size_t)height)
		return 2;

	decoder = quirc_new();
	if (!decoder)
		return 3;
	if (quirc_resize(decoder, (int)width, (int)height) < 0)
		goto done;
	image = quirc_begin(decoder, &actual_width, &actual_height);
	if (!image || actual_width != (int)width
	    || actual_height != (int)height)
		goto done;
	if (fread(image, 1, (size_t)width * height, stdin)
	    != (size_t)width * height)
		goto done;
	quirc_end(decoder);
	/* Dense random data can contain shapes that look like finder patterns,
	 * so the detector may report extra candidates beside the real code
	 * (about 1 image in 600 for pairing payloads). Those never decode.
	 * Require exactly one candidate that decodes, not exactly one candidate.
	 */
	count = quirc_count(decoder);
	for (index = 0; index < count; index++) {
		quirc_extract(decoder, index, &code);
		if (quirc_decode(&code, &candidate) != QUIRC_SUCCESS)
			continue;
		if (decoded++)
			goto done;
		data = candidate;
	}
	if (decoded != 1)
		goto done;
	if (fwrite(data.payload, 1, (size_t)data.payload_len, stdout)
	    != (size_t)data.payload_len)
		goto done;
	result = 0;

done:
	quirc_destroy(decoder);
	return result;
}
