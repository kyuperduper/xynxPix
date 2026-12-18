/* Independent reader for synthetic fixtures; don't use TIFFReadRGBAImage,
 * which would trim each sample to eight bits before this check. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tiffio.h>

static void require(int ok, const char *message) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", message);
        exit(1);
    }
}

static void inspect(TIFF *tif, uint32_t width, uint32_t height,
                    uint32_t *icc_len, void **icc) {
    uint32_t w=0, h=0;
    uint16_t depth=0, samples=0, format=0, photometric=0, orient=0, planes=0, compress=0;
    uint64_t gps=0, exif=0;
    char *text=NULL;
    require(TIFFGetField(tif, TIFFTAG_IMAGEWIDTH, &w) && w==width &&
            TIFFGetField(tif, TIFFTAG_IMAGELENGTH, &h) && h==height, "oriented dimensions");
    TIFFGetFieldDefaulted(tif, TIFFTAG_BITSPERSAMPLE, &depth);
    TIFFGetFieldDefaulted(tif, TIFFTAG_SAMPLESPERPIXEL, &samples);
    TIFFGetFieldDefaulted(tif, TIFFTAG_SAMPLEFORMAT, &format);
    TIFFGetFieldDefaulted(tif, TIFFTAG_PLANARCONFIG, &planes);
    TIFFGetFieldDefaulted(tif, TIFFTAG_ORIENTATION, &orient);
    TIFFGetFieldDefaulted(tif, TIFFTAG_COMPRESSION, &compress);
    require(TIFFGetField(tif, TIFFTAG_PHOTOMETRIC, &photometric) &&
            depth==16 && samples==3 && format==SAMPLEFORMAT_UINT && planes==PLANARCONFIG_CONTIG &&
            photometric==PHOTOMETRIC_RGB && orient==ORIENTATION_TOPLEFT && compress==COMPRESSION_NONE,
            "uncompressed unsigned RGB16 only");
    require(!TIFFGetField(tif, TIFFTAG_GPSIFD, &gps) &&
            !TIFFGetField(tif, TIFFTAG_EXIFIFD, &exif) &&
            !TIFFGetField(tif, TIFFTAG_MAKE, &text) &&
            !TIFFGetField(tif, TIFFTAG_MODEL, &text) &&
            !TIFFGetField(tif, TIFFTAG_DATETIME, &text) &&
            !TIFFGetField(tif, TIFFTAG_ARTIST, &text), "no original GPS, EXIF, camera, time or artist");
    require(TIFFGetField(tif, TIFFTAG_ICCPROFILE, icc_len, icc) && *icc_len >= 128 &&
            memcmp((const char *)*icc + 36, "acsp", 4)==0, "valid embedded ICC required");
}

int main(int argc, char **argv) {
    require(argc==6, "input DNG, unedited TIFF, edited TIFF, width, height");
    uint32_t w=(uint32_t)strtoul(argv[4],NULL,10), h=(uint32_t)strtoul(argv[5],NULL,10);
    require(w>0 && w<=4096 && h>0 && h<=4096, "bounded fixture geometry");
    TIFF *src=TIFFOpen(argv[1],"r"), *flat=TIFFOpen(argv[2],"r"), *grade=TIFFOpen(argv[3],"r");
    require(src && flat && grade, "open all three files");
    uint64_t gps=0;
    require(TIFFGetField(src, TIFFTAG_GPSIFD, &gps) && gps>0, "fixture has actual GPS IFD");
    uint32_t fLen=0,gLen=0;
    void *fICC=NULL,*gICC=NULL;
    inspect(flat,w,h,&fLen,&fICC);
    inspect(grade,w,h,&gLen,&gICC);
    require(fLen==gLen && memcmp(fICC,gICC,fLen)==0, "same ICC as verified baseline Display P3");
    require(TIFFScanlineSize(flat)==(tmsize_t)w*6 && TIFFScanlineSize(grade)==(tmsize_t)w*6,
            "16-bit scanline size, no alpha");
    uint16_t *a=malloc((size_t)w*6),*b=malloc((size_t)w*6);
    require(a && b && TIFFReadScanline(flat,a,h/2,0)>=0 && TIFFReadScanline(grade,b,h/2,0)>=0,
            "read actual unsigned samples");
    uint8_t *seen=calloc(3*65536,1);
    require(seen!=NULL, "level counter");
    unsigned distinct[3]={0,0,0},changed=0;
    for (uint32_t x=8; x+8<w; ++x) for (unsigned c=0; c<3; ++c) {
        const uint16_t v=b[x*3+c];
        if (!seen[c*65536u+v]) { seen[c*65536u+v]=1; ++distinct[c]; }
        changed += a[x*3+c]!=v;
    }
    require(changed>w/2,"nontrivial edited pixels");
    printf("libtiff %ux%u RGB16 · ICC %u bytes match · source GPS removed · scanline changes %u; levels R/G/B %u/%u/%u\n",
           w,h,gLen,changed,distinct[0],distinct[1],distinct[2]);
    free(a);free(b);free(seen);
    TIFFClose(src);TIFFClose(flat);TIFFClose(grade);
    return 0;
}
