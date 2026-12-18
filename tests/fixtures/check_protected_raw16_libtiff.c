/* Independent uint16 scanline oracle. Do not use the eight-bit RGBA API. */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tiffio.h>

typedef struct {
    uint32_t w,h,icc_len;
    unsigned char *icc;
    uint16_t *pixels;
} RGB;
static void check(int ok,const char *msg) { if (!ok) { fprintf(stderr,"FAIL: %s\n",msg); exit(1); } }
static RGB read_rgb(const char *path) {
    TIFF *t=TIFFOpen(path,"r");
    check(t!=NULL,"output opens");
    RGB im={0};
    uint16_t b=0,c=0,o=0,s=0;
    uint64_t gps=0;
    TIFFGetField(t,TIFFTAG_IMAGEWIDTH,&im.w); TIFFGetField(t,TIFFTAG_IMAGELENGTH,&im.h);
    TIFFGetFieldDefaulted(t,TIFFTAG_BITSPERSAMPLE,&b); TIFFGetFieldDefaulted(t,TIFFTAG_SAMPLESPERPIXEL,&c);
    TIFFGetFieldDefaulted(t,TIFFTAG_ORIENTATION,&o); TIFFGetFieldDefaulted(t,TIFFTAG_SAMPLEFORMAT,&s);
    check(im.w>0&&im.h>0&&im.w<=2048&&im.h<=2048&&b==16&&c==3&&o==1&&s==SAMPLEFORMAT_UINT,"unsigned upright 16-bit RGB within synthetic fixture bounds");
    check(TIFFScanlineSize(t)==(tmsize_t)im.w*6,"RGB scanline has no alpha");
    check(!TIFFGetField(t,TIFFTAG_GPSIFD,&gps),"no GPS copied");
    void *icc=NULL;
    check(TIFFGetField(t,TIFFTAG_ICCPROFILE,&im.icc_len,&icc)&&im.icc_len>=128,"ICC tag");
    im.icc=malloc(im.icc_len); im.pixels=malloc((size_t)im.w*im.h*6);
    check(im.icc&&im.pixels,"allocation");
    memcpy(im.icc,icc,im.icc_len);
    for(uint32_t y=0; y<im.h; ++y) check(TIFFReadScanline(t,im.pixels+3*(size_t)y*im.w,y,0)>=0,"read scanline");
    TIFFClose(t);
    return im;
}
static double min(double a,double b){return a<b?a:b;}
static double max(double a,double b){return a>b?a:b;}
static double smooth(double x){x=max(0,min(1,x));return x*x*(3-2*x);}
static double segment(double x,double y,double a,double b,double c,double d){
    double dx=c-a,dy=d-b,t=max(0,min(1,((x-a)*dx+(y-b)*dy)/(dx*dx+dy*dy)));
    return hypot(x-a-t*dx,y-b-t*dy);
}
static double weight(uint32_t x,uint32_t y,uint32_t width,uint32_t height){
    double u=(x+0.5)/width,v=(y+0.5)/height;
    const double xl=.17-.30*.22,xr=.47+.30*.22,yt=.27-.31*.22,yb=.58+.31*.22;
    double rect=min(smooth((u-xl)/(.17-xl)),smooth((xr-u)/(xr-.47)))*
                min(smooth((v-yt)/(.27-yt)),smooth((yb-v)/(yb-.58)));
    double r=hypot((u-.53)/.11,(v-.43)/.13);
    double ell=smooth((1.54-r)/.54);
    double d=min(segment(x+.5,y+.5,.71*width,.70*height,.79*width,.58*height),
                 segment(x+.5,y+.5,.79*width,.58*height,.87*width,.68*height));
    double outer=.035*min(width,height)*1.6,core=.035*min(width,height);
    double brush=smooth((outer-d)/(outer-core));
    return max(rect,max(ell,brush));
}
int main(int argc,char **argv) {
    check(argc==6,"reference, outside, protected, transformed, reference transformed");
    RGB raw=read_rgb(argv[1]),outside=read_rgb(argv[2]),p=read_rgb(argv[3]),crop=read_rgb(argv[4]),baseCrop=read_rgb(argv[5]);
    RGB all[]={raw,outside,p,crop,baseCrop};
    for(int i=1;i<5;++i) check(all[i].icc_len==raw.icc_len&&!memcmp(all[i].icc,raw.icc,raw.icc_len),"ICC same across paths");
    check(raw.w==outside.w&&raw.h==outside.h&&p.w==raw.w&&p.h==raw.h,"untransformed extent");
    unsigned core=0,fade=0,outsideCount=0,adjacent=0,intermediate=0,coreAfter=0,maxError=0;
    for(uint32_t y=0;y<raw.h;++y)for(uint32_t x=0;x<raw.w;++x){
        double w=weight(x,y,raw.w,raw.h);
        size_t i=3*((size_t)y*raw.w+x);
        if(w>=1){++core;check(!memcmp(raw.pixels+i,p.pixels+i,6),"exact untouched core RGB16");}
        else if(w<=0){++outsideCount;check(!memcmp(outside.pixels+i,p.pixels+i,6),"outside remains exactly edited");
            adjacent+=memcmp(raw.pixels+i,p.pixels+i,6)!=0;}
        else {
            ++fade;
            for(int c=0;c<3;++c){
                unsigned a=raw.pixels[i+c],b=outside.pixels[i+c],z=p.pixels[i+c];
                unsigned expect=(unsigned)lround(a*w+b*(1-w)), err=z>expect?z-expect:expect-z;
                if(err>maxError)maxError=err;
                check(err<=1,"each partial blend matches independent rounded weights");
                intermediate+=z!=a&&z!=b;
            }
        }
    }
    uint32_t offx=(uint32_t)lround(raw.h*.125), offy=(uint32_t)lround(raw.w*.125);
    check(crop.w==(uint32_t)lround(raw.h*.625)&&crop.h==(uint32_t)lround(raw.w*.75)&&
          baseCrop.w==crop.w&&baseCrop.h==crop.h,"expected exact post-orientation nonresized crop");
    for(uint32_t y=0;y<crop.h;++y)for(uint32_t x=0;x<crop.w;++x){
        // 90 degrees clockwise + horizontal flip transposes the source.
        uint32_t sx=y+offy,sy=x+offx;
        size_t from=3*((size_t)sy*raw.w+sx),to=3*((size_t)y*crop.w+x);
        check(!memcmp(crop.pixels+to,p.pixels+from,6),"exact protected uint16 after crop and rotation");
        check(!memcmp(baseCrop.pixels+to,raw.pixels+from,6),"exact unedited uint16 after crop and rotation");
        if(weight(sx,sy,raw.w,raw.h)>=1){
            ++coreAfter;check(!memcmp(crop.pixels+to,baseCrop.pixels+to,6),"protected core after crop");
        }
    }
    check(core>1000&&fade>1000&&outsideCount>1000&&adjacent>1000&&intermediate>1000&&coreAfter>1000,"meaningful test coverage");
    printf("source %ux%u; crop %ux%u; ICC %u bytes\n",raw.w,raw.h,crop.w,crop.h,raw.icc_len);
    printf("exact source core %u; exact cropped core %u; exact anchored outside %u (visibly changed %u)\n",
          core,coreAfter,outsideCount,adjacent);
    printf("feather pixels %u; intermediate uint16 components %u; max rounded error %u\n",fade,intermediate,maxError);
    for(int i=0;i<5;++i){free(all[i].pixels);free(all[i].icc);}
    return 0;
}
