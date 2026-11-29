//
//  Super simple UART Test
//
#include <stdio.h>

#define LED (*(volatile unsigned char *)0xFFFFFF00)
#define UART (*(volatile unsigned char *)0xffffff01)
#define UART_STATUS (*(volatile unsigned char *)0xffffff02)
#define UART_IN (*(volatile unsigned char *)0xffffff03)



void sendchar(char c) {
  UART = c;
}


  // We could use printf but want to keep bootloader code small
void sendstring(char * str) {
  int pos=0;
  while(str[pos] != 0) {
        while((UART_STATUS & 0x01)== 1) {};
    sendchar(str[pos++]);

  }
}


int main() {
    LED=1;
//sendstring("Hello World!!!!!!\n");

printf("Hello with printf!\n");



}



