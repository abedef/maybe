// load PORT CONNS REQS_PER_CONN PATH COOKIE : keep-alive HTTP/1.1, one thread per connection
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <time.h>
#include <arpa/inet.h>
#include <netinet/tcp.h>
static int port,reqs; static char req[2048]; static _Atomic long ok,bad; static double*lat;
static double now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
static void*run(void*a){long id=(long)a;int s=socket(AF_INET,SOCK_STREAM,0),one=1;setsockopt(s,IPPROTO_TCP,TCP_NODELAY,&one,4);
 struct sockaddr_in d={.sin_family=AF_INET,.sin_port=htons(port),.sin_addr.s_addr=inet_addr("127.0.0.1")};
 if(connect(s,(void*)&d,sizeof d)){bad+=reqs;return 0;}
 char b[65536];int n=strlen(req);
 for(int i=0;i<reqs;i++){double t=now();if(write(s,req,n)!=n){bad+=reqs-i;break;}
  int len=0,want=-1;while(want<0||len<want){int r=read(s,b+len,sizeof b-1-len);if(r<=0){bad+=reqs-i;close(s);return 0;}len+=r;b[len]=0;
   char*e=strstr(b,"\r\n\r\n");if(want<0&&e){char*c=strcasestr(b,"content-length:");want=e+4-b+(c?atoi(c+15):0);}}
  if(!strncmp(b+9,"200",3))ok++;else bad++;lat[id*reqs+i]=now()-t;}
 close(s);return 0;}
static int cmp(const void*a,const void*b){double x=*(double*)a,y=*(double*)b;return x<y?-1:x>y;}
int main(int c,char**v){port=atoi(v[1]);int k=atoi(v[2]);reqs=atoi(v[3]);snprintf(req,sizeof req,"GET %s HTTP/1.1\r\nHost: localhost\r\nCookie: %s\r\n\r\n",v[4],v[5]);
 lat=calloc(k*(long)reqs,8);pthread_t t[256];double s=now();for(long i=0;i<k;i++)pthread_create(t+i,0,run,(void*)i);for(int i=0;i<k;i++)pthread_join(t[i],0);double e=now()-s;
 long n=k*(long)reqs;qsort(lat,n,8,cmp);printf("%s c=%d: %ld ok %ld bad, %.0f req/s, p50 %.0f us, p99 %.0f us\n",v[4],k,ok,bad,ok/e,lat[n/2]*1e6,lat[n*99/100]*1e6);}
